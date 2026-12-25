"""Write the Markdown changes section for the checked-out Rabbit release."""

import re
import subprocess
import sys

VERSION_TAG = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")
VERSION_ONLY = re.compile(
    rf"(?:(?:bump version to|release(?: version)?|rabbit|更新版本号至|发布)\s*)?v?{VERSION_TAG.pattern}",
    re.I,
)
MAX_CHANGES = 100


def git(*args):
    return subprocess.check_output(["git", *args], text=True).splitlines()


def changelog(version, commit):
    # On a rerun the release tag may already point to this commit.
    tags = git("tag", "--merged", commit, "--sort=-version:refname")
    previous = next((tag for tag in tags if tag != version and VERSION_TAG.fullmatch(tag)), None)
    revisions = f"{previous}..{commit}" if previous else commit
    subjects = git("log", "--no-merges", "--format=%s", revisions)
    changes = [subject for subject in subjects if subject and not VERSION_ONLY.fullmatch(subject)]

    print("## 更新日志\n")
    for subject in changes[:MAX_CHANGES]:
        print(f"- {subject}")
    if not changes:
        print(f"- 发布 Rabbit {version}")
    if len(changes) > MAX_CHANGES:
        print("- 更多变更请查看完整提交记录。")
    print()
    if previous:
        compare = f"https://github.com/iuxt/Rabbit/compare/{previous}...{version}"
        print(f"## 完整提交记录\n\n[{previous} → {version}]({compare})\n")


if __name__ == "__main__":
    changelog(sys.argv[1], sys.argv[2])
