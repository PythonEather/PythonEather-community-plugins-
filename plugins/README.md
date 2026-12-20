# Adding a plugin

You can send a plugin from the app, or open a pull request yourself. Both ways run the same rules, and the maintainer reads every plugin before it is listed.

## From the app (easiest)

1. Open **Plugins > Community** and tap **+** (Share a plugin). You need a GitHub account.
2. Pick one of your plugins. Read the rules at the top and tick that you made it or have permission to share it.
3. Fill in the author, a description and a category. The name and the version come from the plugin itself. The page tells you what to fix before it lets you go on.
4. Press **Save** to keep the file, then **Open GitHub**. The title and the details are filled in for you.
5. Attach the saved file to the issue with the add files button under the text box. If GitHub does not accept a `.json` file, rename it so it ends in `.txt` and attach it again.
6. Press **Submit new issue**. Within a minute a bot answers in the issue and makes a pull request from it. If it says it could not, read its reason, fix it, then close the issue and open it again.
7. The maintainer reads the plugin and merges it. A few minutes later it shows up in **Browse**.

## With a pull request

1. Make a folder `plugins/<slug>/` (lower case letters, digits and `-`).
2. Put your plugin file in it (`.json`, `.js`, `.lua` or `.zip` with `plugin.json` at the top). A plugin with models, textures or other files goes into a `.zip` (up to 20 MB; a single file is up to 2 MB). Next to a zip the text files of it must sit in `_source/` so they can be read on the pull request; the bot makes this folder for you.
3. Copy `plugins/_template/meta.json` next to it and fill it in. `file` is the name of your plugin file. `github` is YOUR GitHub user name: it must be the account that opens the pull request.
4. Optional: `screenshot.png` (under 1 MB).
5. Open a pull request. A check runs on it. When it is merged, `index.json` is rebuilt by itself.

## The rules

- Share only a plugin you made, or one whose author said you may.
- `name`: at most 40 characters, with at least two letters from a to z or digits (the folder is made from it).
- `description`: 20 to 200 characters.
- `author`: your real name or nickname, not "Me" or "your name".
- `version`: has a number, for example `1.0`. It has to be the same as the version written inside the plugin file.
- `name` has to be the same as the name written inside the plugin file. The check fails when `meta.json` describes another file than the one it points to.
- `category`: one of `weather`, `effects`, `games`, `themes`, `tools`, `other`.
- No private keys, tokens or passwords inside the plugin. The check refuses them.
- A single file is 2 MB at most, a `.zip` 20 MB.
- `min_app` (optional): the oldest app version the plugin needs. The app sends it for you. Older apps show "needs a newer app" instead of installing the plugin.

## What the app shows

A plugin with web addresses or network calls gets a **network** mark. A plugin that runs code built from text (`eval` and the like) is read by hand first. Everyone who installs a plugin runs its code on their phone, so the maintainer reads every one before merging it.

## Who owns a plugin, and updates

The owner is the GitHub account in `meta.json`. Only that account can send changes to it, and the check on a pull request fails otherwise. Nobody but the maintainer changes the rest of the repository.

To update your plugin, raise `version`: phones install an update only when the version is higher. Send it again the same way, from the app or with a pull request.
