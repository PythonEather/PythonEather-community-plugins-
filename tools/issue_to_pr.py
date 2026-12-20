#!/usr/bin/env python3
"""Turns a plugin submission issue (made by Share in the app) into a pull request.

Run by .github/workflows/plugin-issue.yml with the issue event in GITHUB_EVENT_PATH and `gh` logged in.

What it does:
  1. Reads the meta.json block of the issue and downloads the attached plugin file.
  2. Builds plugins/<slug>/ on a new branch. The "github" owner is the account that opened the issue,
     never something typed in the issue. The file name is the real name of the attachment.
  3. Runs the same rules as a pull request (tools/owner_check.py and tools/build_index.py --check).
  4. If all is well: pushes the branch and opens the pull request (it closes the issue when merged).
     If not: comments on the issue with the reason and opens nothing.

Nothing from the issue is ever put into a shell command. The maintainer still presses Merge.
"""
import json, os, re, shutil, subprocess, sys, urllib.parse, urllib.request, zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(ROOT)
sys.path.insert(0, os.path.join(ROOT, "tools"))
import build_index  # the same limits and the same zip reading as the check

MAX_FILE = build_index.MAX_FILE
MAX_ZIP = build_index.MAX_ZIP
EXT = {".json", ".js", ".lua", ".zip"}
CATEGORIES = {"weather", "effects", "games", "themes", "tools", "other"}
SLUG = re.compile(r"^[a-z0-9][a-z0-9-]{1,40}$")
LOGIN = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$")


class Reject(Exception):
    pass


def run(args, stdin=None, env=None):
    e = dict(os.environ)
    if env:
        e.update(env)
    return subprocess.run(args, input=stdin, capture_output=True, text=True, env=e)


def git(*args):
    r = run(["git", *args])
    if r.returncode != 0:
        raise RuntimeError("git %s failed: %s" % (" ".join(args[:2]), r.stderr.strip()[:300]))
    return r.stdout


def comment(number, text):
    run(["gh", "issue", "comment", str(number), "--body-file", "-"], stdin=text)


def slug_of(name):
    s = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")[:40].strip("-")
    return s if len(s) >= 2 else "my-plugin"


def read_meta(body):
    m = re.search(r"```json\s*\n(.*?)\n\s*```", body or "", re.S)
    if not m:
        raise Reject("I could not find the `meta.json` block in this issue. Submit again from the app (Plugins > Community > Share).")
    try:
        meta = json.loads(m.group(1))
    except Exception:
        raise Reject("The `meta.json` block in this issue is not valid JSON.")
    if not isinstance(meta, dict):
        raise Reject("The `meta.json` block in this issue is not an object.")
    out = {}
    for k in ("name", "author", "version", "category", "description"):
        v = meta.get(k)
        if not isinstance(v, str) or not v.strip():
            raise Reject("The submission has no \"%s\"." % k)
        out[k] = v.strip()
    if out["category"] not in CATEGORIES:
        raise Reject("Category must be one of: " + ", ".join(sorted(CATEGORIES)) + ".")
    if isinstance(meta.get("min_app"), str) and 0 < len(meta["min_app"].strip()) <= 40:
        out["min_app"] = meta["min_app"].strip()
    return out


def find_attachment(body, repo):
    pat = r"https://github\.com/(?:user-attachments/files/\d+|%s/files/\d+)/[^\s)\]>\"'<]+" % re.escape(repo)
    for url in re.findall(pat, body or "", re.I):
        name = urllib.parse.unquote(url.rsplit("/", 1)[-1])
        name = re.sub(r"[^A-Za-z0-9._-]", "_", name)
        if os.path.splitext(name)[1].lower() in EXT | {".txt"}:
            return url, name
    raise Reject("I could not find the plugin file in this issue. Attach it (drag it into the text box), then close and reopen this issue. "
                 "If GitHub refuses `.json`, rename the file to `.txt` or zip it.")


def download(url):
    u = urllib.parse.urlparse(url)
    if u.scheme != "https" or u.netloc != "github.com":
        raise Reject("The attachment must be hosted on github.com.")
    req = urllib.request.Request(url, headers={"User-Agent": "catalog-bot"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            data = r.read(MAX_ZIP + 1)
    except Exception as e:
        raise Reject("I could not download the attached file (%s)." % type(e).__name__)
    if len(data) > MAX_ZIP:
        raise Reject("The plugin file is over %d MB." % (MAX_ZIP // (1024 * 1024)))
    if not data:
        raise Reject("The attached file is empty.")
    return data


def fence(text):
    return "```\n" + text.replace("```", "'''").strip() + "\n```"


def main():
    with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as f:
        event = json.load(f)
    issue = event["issue"]
    number = issue["number"]
    author = issue["user"]["login"]
    repo = os.environ.get("GITHUB_REPOSITORY") or event["repository"]["full_name"]
    default = event["repository"]["default_branch"]
    try:
        if not LOGIN.match(author):
            raise Reject("I cannot use the account name `%s`." % author)
        meta = read_meta(issue.get("body"))
        url, fname = find_attachment(issue.get("body"), repo)
        data = download(url)
        if os.path.splitext(fname)[1].lower() == ".txt":
            try:
                json.loads(data.decode("utf-8"))
            except Exception:
                raise Reject("The attached `.txt` is not JSON. A `.js` or `.lua` plugin has to be attached as a `.zip` with a `plugin.json` at its top.")
            fname = os.path.splitext(fname)[0] + ".json"
        if not fname.lower().endswith(".zip") and len(data) > MAX_FILE:
            raise Reject("A single plugin file can be 2 MB at most. A plugin with more in it goes into a `.zip` (up to %d MB)." % (MAX_ZIP // (1024 * 1024)))
        slug = slug_of(meta["name"])
        if not SLUG.match(slug):
            raise Reject("I cannot make a folder name from \"%s\"." % meta["name"][:40])

        branch = "plugin/%s-%d" % (slug, number)
        git("config", "user.name", "github-actions[bot]")
        git("config", "user.email", "41898282+github-actions[bot]@users.noreply.github.com")
        git("fetch", "-q", "origin", default)
        git("checkout", "-q", "-B", branch, "origin/" + default)

        folder = os.path.join("plugins", slug)
        mp = os.path.join(folder, "meta.json")
        old = None
        if os.path.isfile(mp):
            try:
                old = json.load(open(mp, encoding="utf-8"))
            except Exception:
                old = {}
        os.makedirs(folder, exist_ok=True)
        if isinstance(old, dict) and isinstance(old.get("file"), str) and old["file"] != fname:
            oldfile = os.path.join(folder, os.path.basename(old["file"]))
            if os.path.isfile(oldfile):
                os.remove(oldfile)
        with open(os.path.join(folder, fname), "wb") as f:
            f.write(data)
        out = {"name": meta["name"], "author": meta["author"], "github": author, "version": meta["version"],
               "category": meta["category"], "description": meta["description"], "file": fname}
        if "min_app" in meta:
            out["min_app"] = meta["min_app"]
        with open(mp, "w", encoding="utf-8") as f:
            json.dump(out, f, indent=2, ensure_ascii=False)
            f.write("\n")
        # a zip comes with its text files in _source/, so the pull request shows what is inside it
        src = os.path.join(folder, build_index.SRC_DIR)
        shutil.rmtree(src, ignore_errors=True)
        others = []
        if fname.lower().endswith(".zip"):
            try:
                srcs = build_index.zip_sources(os.path.join(folder, fname))
                with zipfile.ZipFile(os.path.join(folder, fname)) as z:
                    others = ["%s (%d KB)" % (i.filename, max(1, i.file_size // 1024)) for i in z.infolist()
                              if not i.is_dir() and i.filename not in srcs][:15]
            except Exception as e:
                raise Reject("The `.zip` is not valid: %s." % e)
            for n, b in srcs.items():
                dest = os.path.join(src, *n.split("/"))
                os.makedirs(os.path.dirname(dest), exist_ok=True)
                with open(dest, "wb") as f:
                    f.write(b)
        git("add", "-A", "plugins/" + slug)
        if run(["git", "diff", "--cached", "--quiet"]).returncode == 0:
            raise Reject("`%s` is already listed with exactly this file and these details, so there is nothing to change." % slug)
        updating = old is not None
        git("commit", "-q", "-m", ("Update %s" if updating else "Add %s") % meta["name"].replace("@", "")[:40])

        # the same rules a pull request gets; the rule files come from the default branch, which is what is checked out here
        own = run(["python3", "tools/owner_check.py"], env={"PR_AUTHOR": author, "BASE_REF": "origin/" + default})
        if own.returncode != 0:
            errs = [l[6:] for l in own.stdout.splitlines() if l.startswith("ERROR ")]
            raise Reject("Not allowed:\n\n" + "\n".join("- " + e for e in errs or [own.stdout.strip()[:300]]))
        chk = run(["python3", "tools/build_index.py", "--check"])
        if chk.returncode != 0:
            errs = [l[6:] for l in chk.stdout.splitlines() if l.startswith("ERROR ")]
            raise Reject("The plugin did not pass the check:\n\n" + "\n".join("- " + e for e in errs or [chk.stdout.strip()[-300:]]))
        mine = [l for l in chk.stdout.splitlines() if re.match(r"^(ok|NOTE)\s+%s[ :]" % re.escape(slug), l)]

        git("push", "-q", "--force", "origin", "HEAD:refs/heads/" + branch)

        notes = []
        if updating and str(old.get("version", "")).strip() == meta["version"]:
            notes.append("The version is the same as the listed one (`%s`). Phones only update when it is higher." % meta["version"])
        body = "\n".join([
            "From issue #%d, sent from the app by @%s." % (number, author),
            "",
            "**Plugin:** %s (`plugins/%s/`)" % (("update of " if updating else "new, ") + "`" + fname + "`", slug),
            "**Owner on record:** `%s` (the account that opened the issue)" % author,
            "",
            "**Checks run by the bot** (the same rules as the Catalog check):",
            fence("\n".join(mine) or "ok"),
            *(["", "**A zip:** its text files are in `plugins/%s/_source/`, so you can read them in Files changed (the check makes sure they match the zip)." % slug] if fname.lower().endswith(".zip") else []),
            *(["Other files inside (not text): " + ", ".join("`%s`" % o for o in others)] if others else []),
            *(["", *["- " + n for n in notes]] if notes else []),
            "",
            "Open **Files changed**, read the plugin (look for network calls and `eval`), then merge. Merging closes the issue.",
            "",
            "Closes #%d" % number,
        ])
        title = ("Update %s" if updating else "Add %s") % meta["name"].replace("@", "")[:40]
        have = run(["gh", "pr", "list", "--head", branch, "--state", "open", "--json", "number", "--jq", ".[0].number"])
        pr = have.stdout.strip()
        if pr:
            comment(number, "I updated pull request #%s with your new file. The maintainer will review it." % pr)
        else:
            made = run(["gh", "pr", "create", "--base", default, "--head", branch, "--title", title, "--body-file", "-"], stdin=body)
            if made.returncode != 0:
                raise RuntimeError("gh pr create failed: " + (made.stderr.strip()[:300] or made.stdout.strip()[:300]))
            m = re.search(r"/pull/(\d+)", made.stdout)
            pr = m.group(1) if m else "?"
            comment(number, "Thanks! I made pull request #%s from your submission. The maintainer reads the plugin and merges it. "
                            "When it is merged this issue closes by itself and the plugin shows up in the Community library within a minute or two." % pr)
        print("ok: pull request #%s for issue #%d" % (pr, number))
        return 0
    except Reject as e:
        comment(number, "I could not make a pull request from this issue.\n\n%s\n\n"
                        "Fix it (edit the issue or attach the file again), then **close and reopen** this issue and I will try again." % e)
        print("rejected: %s" % e)
        return 0
    except Exception as e:
        comment(number, "The plugin bot broke on this issue. The maintainer can see why in the Actions tab.")
        print("ERROR: %s" % e)
        return 1


if __name__ == "__main__":
    sys.exit(main())
