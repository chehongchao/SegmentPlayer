#!/usr/bin/env python3
"""SegmentPlayer: import a complete release ZIP, pull, commit and push.
Python 3.9+ and Git. No third-party Python packages or embedded credentials.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys
import zipfile

REMOTE = "https://github.com/chehongchao/SegmentPlayer.git"
DEFAULT_REPO = Path.home() / "SegmentPlayer-git"
PREFERENCES = Path.home() / ".segmentplayer-git-sync.json"
PROJECT = "SegmentPlayer.xcodeproj/project.pbxproj"
REQUIRED = {PROJECT, "Podfile", "README.md", ".gitignore",
            "SegmentPlayer/App/SegmentPlayerApp.swift", ".github/workflows/build-ipa.yml"}


class SyncError(Exception):
    pass


def git(repo, *args, capture=False, data=None, allowed=(0,)):
    command = ["git"] + (["-C", str(repo)] if repo is not None else []) + list(args)
    try:
        result = subprocess.run(command, input=data, stdout=subprocess.PIPE if capture else None)
    except FileNotFoundError as exc:
        raise SyncError("没有找到 Git。请安装 Git 并将其加入 PATH。") from exc
    if result.returncode not in allowed:
        raise SyncError(f"Git 操作失败：{' '.join(args[:3])}（退出码 {result.returncode}）")
    return result.stdout if capture else result.returncode


def output(repo, *args):
    return git(repo, *args, capture=True).decode("utf-8").strip()


def names(raw):
    return set(raw.decode("utf-8").rstrip("\0").split("\0")) - {""}


def version(data):
    matches = set(re.findall(rb'MARKETING_VERSION\s*=\s*"?(\d+\.\d+\.\d+)"?\s*;', data))
    if len(matches) != 1:
        raise SyncError("无法识别唯一的项目版本号。")
    return tuple(map(int, matches.pop().split(b".")))


def valid_path(name):
    parts = name.split("/")
    if any(not p or p in (".", "..") or p.endswith((".", " "))
           or re.search(r'[<>:"\\|?*\x00-\x1f]', p)
           or re.fullmatch(r'(?i)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\..*)?', p)
           or p.casefold() in {".git", "git~1"} for p in parts):
        raise SyncError(f"ZIP 内存在不支持的路径：{name}")


def forbidden(name):
    p = PurePosixPath(name)
    parts = {x.lower() for x in p.parts}
    return bool(parts & {".git", "__pycache__", "pods", "build", "deriveddata", "dist",
                         "xcuserdata", ".swiftpm", "segmentplayer.xcworkspace", "__macosx"}) or (
        p.suffix.lower() in {".p12", ".mobileprovision", ".keychain-db", ".ipa", ".xcuserstate", ".pfx", ".pem", ".key"}
        or p.name.lower() in {".ds_store", ".env"} or p.name.lower().startswith(".env."))


def read_release(archive):
    """Validate and read the whole release before touching the working tree."""
    with zipfile.ZipFile(archive) as z:
        infos = [i for i in z.infolist() if not i.is_dir()]
        roots = [i.filename[:-len(PROJECT)] for i in infos
                 if i.filename == PROJECT or i.filename.endswith("/" + PROJECT)]
        if len(roots) != 1:
            raise SyncError("请选择完整的 SegmentPlayer 源码 ZIP（不是 IPA 或单独补丁）。")
        prefix = roots[0]
        files = {}
        folded = {}
        if sum(i.file_size for i in infos) > 128 * 1024 * 1024:
            raise SyncError("源码 ZIP 解压后超过 128 MiB，请检查是否误打包了媒体、依赖或构建产物。")
        for i in infos:
            if not i.filename.startswith(prefix):
                raise SyncError("ZIP 含有项目根目录之外的文件。")
            name = i.filename[len(prefix):]
            valid_path(i.filename)
            if forbidden(name):
                raise SyncError(f"ZIP 中包含不应提交的文件：{name}")
            mode = i.external_attr >> 16 if i.create_system == 3 else 0
            if stat.S_IFMT(mode) not in (0, stat.S_IFREG):
                raise SyncError(f"ZIP 含有非普通文件：{name}")
            # Check both files and directory spellings on case-insensitive systems.
            for p in [PurePosixPath(name), *PurePosixPath(name).parents]:
                if p == PurePosixPath("."):
                    continue
                text = str(p)
                previous = folded.setdefault(text.casefold(), text)
                if previous != text:
                    raise SyncError(f"ZIP 中存在大小写冲突：{previous} / {text}")
            if name in files:
                raise SyncError(f"ZIP 中存在重复文件：{name}")
            files[name] = (z.read(i), mode & 0o111)
        if not REQUIRED <= files.keys():
            raise SyncError("源码 ZIP 缺少项目关键文件。")
        for name in files:
            if any(str(p) in files for p in PurePosixPath(name).parents):
                raise SyncError(f"ZIP 中文件和文件夹冲突：{name}")
    return files, version(files[PROJECT][0])


def same_remote(actual, expected):
    if expected != REMOTE:  # Used by offline integration tests with a local bare repo.
        return actual == expected
    url = actual.rstrip("/").removesuffix(".git").lower()
    return url in {"https://github.com/chehongchao/segmentplayer",
                   "git@github.com:chehongchao/segmentplayer",
                   "ssh://git@github.com/chehongchao/segmentplayer"}


def clean(repo):
    if output(repo, "status", "--porcelain", "--untracked-files=all"):
        raise SyncError("本地仓库存在未提交的更改或未跟踪文件。请先处理，脚本不会自动丢弃它们。")


def prepare(repo, remote):
    if not repo.exists() or (repo.is_dir() and not any(repo.iterdir())):
        repo.parent.mkdir(parents=True, exist_ok=True)
        print(f"正在克隆到 {repo}", flush=True)
        git(None, "clone", "--", remote, str(repo))
    if not repo.is_dir() or Path(output(repo, "rev-parse", "--show-toplevel")).resolve() != repo.resolve():
        raise SyncError("所选文件夹不是 Git 仓库根目录。")
    for args in [("remote", "get-url", "--all", "origin"),
                 ("remote", "get-url", "--push", "--all", "origin")]:
        urls = output(repo, *args).splitlines()
        if len(urls) != 1 or not same_remote(urls[0], remote):
            raise SyncError("origin 的拉取或推送地址不是预期的 SegmentPlayer 仓库。")
    branch = output(repo, "branch", "--show-current")
    if branch not in {"main", "master"}:
        raise SyncError("请切换到 main 或 master 分支后再同步。")
    clean(repo)
    print(f"正在拉取 origin/{branch}（仅快进）…", flush=True)
    git(repo, "pull", "--ff-only", "--no-rebase", "origin", branch)
    clean(repo)
    return branch


def tracked_files(repo):
    result = git(repo, "ls-files", "--stage", "-z", capture=True)
    tracked = set()
    for line in result.decode("utf-8").split("\0"):
        if not line:
            continue
        meta, name = line.split("\t", 1)
        mode, _, stage = meta.split()
        if mode not in {"100644", "100755"} or stage != "0":
            raise SyncError("本地仓库存在子模块、符号链接或未解决的合并冲突。")
        valid_path(name)
        tracked.add(name)
    return tracked


def preflight(repo, files, tracked):
    # Do not overwrite ignored local files or follow symlinks, even inside a directory.
    removed = tracked - files.keys()
    for name in files:
        target = repo / name
        for p in (target, *target.parents):
            if p == repo:
                break
            if p.is_symlink():
                raise SyncError(f"同步路径包含符号链接：{p}")
        if target.exists() and name not in tracked:
            if not target.is_dir():
                raise SyncError(f"新版文件会覆盖本地未跟踪文件：{name}")
            # A directory may become a file only when every child is a removed tracked file.
            for p in target.rglob("*"):
                if p.is_symlink() or (not p.is_dir() and p.relative_to(repo).as_posix() not in removed):
                    raise SyncError(f"新版文件会覆盖本地目录资料：{name}")
        for p in target.parents:
            if p == repo:
                break
            if p.exists() and not p.is_dir() and p.relative_to(repo).as_posix() not in removed:
                raise SyncError(f"新版目录与本地文件冲突：{p}")
    return removed


def sync(archive, repo, confirm, remote=REMOTE):
    files, new_version = read_release(archive)
    label = ".".join(map(str, new_version))
    repo = repo.resolve()
    branch = prepare(repo, remote)
    tracked = tracked_files(repo)
    old_project = repo / PROJECT
    if old_project.exists() and new_version < version(old_project.read_bytes()):
        raise SyncError("ZIP 的版本低于当前仓库版本。已停止，避免旧源码覆盖新版。")
    removed = preflight(repo, files, tracked)
    changed = [name for name, (data, _) in files.items()
               if not (repo / name).is_file() or (repo / name).read_bytes() != data]
    ahead = int(output(repo, "rev-list", "--count", f"origin/{branch}..HEAD"))
    summary = (f"项目版本：v{label}\n仓库：{repo}\n目标：origin/{branch}\n"
               f"新增或更新：{len(changed)} 个文件\n删除已跟踪的旧文件：{len(removed)} 个\n"
               f"已有待推送提交：{ahead} 个\n\n将按完整 ZIP 同步源码、提交并推送。"
               "未跟踪的本地文件不会被删除。\n是否继续？")
    if not confirm(summary):
        return None
    if changed or removed:
        # Fail before writing source if Git identity is missing.
        try:
            output(repo, "var", "GIT_AUTHOR_IDENT")
            output(repo, "var", "GIT_COMMITTER_IDENT")
        except SyncError as exc:
            raise SyncError("请先通过 git config 设置 user.name 和 user.email，再同步。") from exc
    # Remove only paths previously tracked by Git and omitted from this complete release.
    for name in sorted(removed, key=lambda x: (-x.count("/"), x)):
        p = repo / name
        p.unlink(missing_ok=True)
        for parent in p.parents:
            if parent == repo:
                break
            try:
                parent.rmdir()
            except OSError:
                break
    for name, (data, executable) in files.items():
        p = repo / name
        if p.is_dir():
            # Remove remaining empty directories only, never recursively delete files.
            for child in sorted(p.rglob("*"), key=lambda x: -len(x.parts)):
                if child.is_dir():
                    child.rmdir()
            p.rmdir()
        p.parent.mkdir(parents=True, exist_ok=True)
        if not p.exists() or p.read_bytes() != data:
            p.write_bytes(data)
        if os.name != "nt":
            p.chmod(0o755 if executable else 0o644)
    paths = sorted(set(files) | removed)
    # Stage only the release's file paths and tracked deletions, not unrelated local files.
    payload = ("\0".join(paths) + "\0").encode("utf-8")
    git(repo, "--literal-pathspecs", "add", "-A", "--pathspec-from-file=-", "--pathspec-file-nul", data=payload)
    if git(repo, "diff", "--cached", "--quiet", allowed=(0, 1)) == 1:
        git(repo, "commit", "-m", f"Update SegmentPlayer v{label}")
    else:
        print("源码没有新变化，无需重复提交。", flush=True)
    git(repo, "push", "origin", f"HEAD:refs/heads/{branch}")
    commit = output(repo, "rev-parse", "--short", "HEAD")
    return f"同步完成：v{label}\n分支：{branch}\n提交：{commit}\n仓库：{repo}\n已推送到 origin；GitHub Actions 是否构建成功需在网页查看。"


def last_repo():
    try:
        return Path(json.loads(PREFERENCES.read_text(encoding="utf-8"))["repo"])
    except (OSError, ValueError, KeyError, TypeError):
        return None


def remember_repo(repo):
    try:
        PREFERENCES.write_text(json.dumps({"repo": str(repo.resolve())}, ensure_ascii=False), encoding="utf-8")
    except OSError:
        print("提示：无法保存上次使用的仓库目录。", flush=True)


def main():
    parser = argparse.ArgumentParser(description="SegmentPlayer ZIP 一键同步到 GitHub")
    parser.add_argument("archive", nargs="?", type=Path, help="完整源码 ZIP，不填则弹出选择窗口")
    parser.add_argument("--repo", type=Path, help="本地仓库目录（空目录可自动克隆）")
    parser.add_argument("--yes", action="store_true", help="跳过同步确认，仍进行全部校验")
    args = parser.parse_args()
    root = None
    gui = args.archive is None
    try:
        if gui:
            import tkinter as tk
            from tkinter import filedialog, messagebox
            try:
                root = tk.Tk()
            except tk.TclError as exc:
                raise SyncError("无法打开文件选择窗口，请在命令行传入 ZIP 路径。") from exc
            root.withdraw()
            selected = filedialog.askopenfilename(parent=root, title="选择 SegmentPlayer 完整源码 ZIP", filetypes=[("ZIP 源码压缩包", "*.zip")])
            if not selected:
                return 0
            archive = Path(selected)
        else:
            archive = args.archive
        repo = args.repo or last_repo()
        if repo is None and gui:
            if messagebox.askyesno("选择本地仓库", f"是否使用默认仓库目录？\n{DEFAULT_REPO}\n\n选择“否”可指定已有克隆或空文件夹。", parent=root):
                repo = DEFAULT_REPO
            else:
                selected = filedialog.askdirectory(parent=root, title="选择已有 Git 仓库根目录或空文件夹")
                if not selected:
                    return 0
                repo = Path(selected)
        repo = (repo or DEFAULT_REPO).expanduser().resolve()
        def confirm(message):
            print(message, flush=True)
            if args.yes:
                return True
            if gui:
                return messagebox.askyesno("确认同步并推送", message, parent=root)
            return input("输入 y 继续：").strip().lower() == "y"
        result = sync(archive.expanduser(), repo, confirm)
        if result:
            remember_repo(repo)
            print(result, flush=True)
            if gui:
                messagebox.showinfo("SegmentPlayer", result, parent=root)
        else:
            print("已取消同步。", flush=True)
        return 0
    except (SyncError, OSError, ValueError, RuntimeError, zipfile.BadZipFile, ImportError, EOFError) as exc:
        message = f"同步未完成：{exc}\n不会强制推送或重置仓库。若已提交但推送失败，可修复原因后重新运行同一 ZIP。"
        print(message, file=sys.stderr, flush=True)
        if root is not None:
            messagebox.showerror("同步未完成", message, parent=root)
        return 1
    except KeyboardInterrupt:
        print("\n操作已中断。", file=sys.stderr)
        return 130
    finally:
        if root is not None:
            root.destroy()


if __name__ == "__main__":
    sys.exit(main())
