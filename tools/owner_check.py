#!/usr/bin/env python3
"""Pull request rule: every plugin belongs to the GitHub account written in its meta.json ("github").

  PR_AUTHOR=<login of the pull request> BASE_REF=origin/main python3 tools/owner_check.py

- A NEW plugin must name the account that opens the pull request, so the owner is whoever really sent it.
- An EXISTING plugin (also deleting it) can be changed only by the account named in the meta.json it already has on the base branch,
  and that name cannot be changed in the same pull request.
- Nobody but the maintainer changes anything outside plugins/<slug>/ (the checker, the workflow, index.json, the README).
The workflow runs THIS file as it is on the base branch, so a pull request cannot edit the rule it is checked by.
"""
import json, os, re, subprocess, sys

MAINTAINER = "pythoneather"
author = os.environ.get("PR_AUTHOR", "").strip().lower()
BOT = "github-actions[bot]"
# a plugin sent from the app is opened by the Actions bot; the real sender is the first line of the bot's PR body
if author == BOT:
    m = re.match(r"From issue #\d+, sent from the app by @([A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?)\.", os.environ.get("PR_BODY", ""))
    if m:
        author = m.group(1).lower()
base = os.environ.get("BASE_REF", "origin/main")

def git(*args):
    return subprocess.run(["git", *args], capture_output=True, text=True)

def owner_on_base(slug):
    """None: the plugin is not on the base branch. Otherwise the github name in its meta.json ('' when it has none)."""
    r = git("show", "%s:plugins/%s/meta.json" % (base, slug))
    if r.returncode != 0:
        return None
    try:
        return str(json.loads(r.stdout).get("github", "")).strip().lower()
    except Exception:
        return ""

def owner_in_pr(slug):
    p = os.path.join("plugins", slug, "meta.json")
    if not os.path.isfile(p):
        return None
    try:
        return str(json.load(open(p, encoding="utf-8")).get("github", "")).strip().lower()
    except Exception:
        return ""

def main():
    if not author:
        print("ERROR: PR_AUTHOR is not set")
        return 1
    diff = git("diff", "--name-status", "--no-renames", base + "...HEAD")
    if diff.returncode != 0:
        print("ERROR: cannot read the changes of this pull request: " + diff.stderr.strip())
        return 1
    paths = []
    for line in diff.stdout.splitlines():
        parts = line.split("\t", 1)
        if len(parts) == 2:
            paths.append(parts[1])
    if not paths:
        print("ok: nothing changed")
        return 0
    if author == MAINTAINER:
        print("ok: the maintainer (%s) may change anything" % author)
        return 0
    errors, slugs = [], set()
    for p in paths:
        m = re.match(r"^plugins/([a-z0-9][a-z0-9-]*)/", p)
        if m:
            slugs.add(m.group(1))
        else:
            errors.append("%s: only the maintainer changes files outside plugins/<your-plugin>/" % p)
    for slug in sorted(slugs):
        was = owner_on_base(slug)
        now = owner_in_pr(slug)
        if was is None:
            if now != author:
                errors.append("plugins/%s: this is a new plugin, so meta.json must say \"github\": \"%s\" (the account that opens this pull request)" % (slug, author))
        else:
            if was == "":
                errors.append("plugins/%s: this plugin has no owner on record; ask the maintainer to add \"github\" to its meta.json" % slug)
            elif was != author:
                errors.append("plugins/%s: this plugin belongs to GitHub user \"%s\"; only that account can change it" % (slug, was))
            elif now is not None and now != was:
                errors.append("plugins/%s: the \"github\" owner of a plugin cannot be changed in a pull request" % slug)
    for e in errors:
        print("ERROR " + e)
    if errors:
        return 1
    print("ok: %s may change %s" % (author, ", ".join(sorted(slugs))))
    return 0

if __name__ == "__main__":
    sys.exit(main())
