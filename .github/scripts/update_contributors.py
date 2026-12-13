"""Write the repository's contributors into README.md.

Replaces everything between the `contributors:start` and `contributors:end`
comments with a round avatar for each contributor, most commits first.
AI assistants and bots (Claude, Codex, CodeRabbit, any `[bot]` account) are
left out. Uses only the standard library, so the workflow needs no install.
"""

import json
import os
import re
import sys
import urllib.request
from pathlib import Path

REPO = os.environ.get("GITHUB_REPOSITORY", "phravins/QuantumBilling")
README = Path(__file__).resolve().parents[2] / "README.md"
EXCLUDED = {"claude"}
EXCLUDED_PARTS = ("codex", "coderabbit", "[bot]")
BLOCK = re.compile(r"(<!-- contributors:start[^>]*-->\n).*?(<!-- contributors:end -->)", re.S)


def contributors():
    headers = {"Accept": "application/vnd.github+json", "User-Agent": "contributors-readme"}
    if token := os.environ.get("GITHUB_TOKEN"):
        headers["Authorization"] = f"Bearer {token}"

    page, found = 1, []
    while True:
        url = f"https://api.github.com/repos/{REPO}/contributors?per_page=100&page={page}"
        with urllib.request.urlopen(urllib.request.Request(url, headers=headers)) as response:
            batch = json.load(response)
        if not batch:
            return found
        found.extend(batch)
        page += 1


def shown(person):
    login = person["login"].lower()
    return (
        person.get("type") == "User"
        and login not in EXCLUDED
        and not any(part in login for part in EXCLUDED_PARTS)
    )


def avatar(person):
    login, user_id = person["login"], person["id"]
    image = (
        f"https://images.weserv.nl/?url=avatars.githubusercontent.com/u/{user_id}"
        "&w=128&h=128&fit=cover&mask=circle&maxage=7d"
    )
    return (
        f'  <a href="https://github.com/{login}" title="{login}">'
        f'<img src="{image}" width="64" height="64" alt="{login}"></a>'
    )


def main():
    people = [person for person in contributors() if shown(person)]
    if not people:
        sys.exit("No contributors returned; leaving README.md unchanged.")

    text = README.read_text(encoding="utf-8")
    if not BLOCK.search(text):
        sys.exit("README.md has no contributors:start/contributors:end block.")

    grid = "<p>\n" + "\n".join(avatar(person) for person in people) + "\n</p>\n"
    updated = BLOCK.sub(lambda m: m.group(1) + grid + m.group(2), text, count=1)

    if updated != text:
        README.write_text(updated, encoding="utf-8")
    print(f"{len(people)} contributors: {', '.join(p['login'] for p in people)}")


if __name__ == "__main__":
    main()
