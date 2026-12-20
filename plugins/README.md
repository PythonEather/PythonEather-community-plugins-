# Adding a plugin

1. Make a folder `plugins/<slug>/` (lower case letters, digits and `-`).
2. Put your plugin file in it (`.json`, `.js`, `.lua` or `.zip` with `plugin.json` at the top). A plugin with models, textures or other files goes into a `.zip` (up to 20 MB; a single file is up to 2 MB). Next to a zip the text files of it must sit in `_source/` so they can be read on the pull request; the bot makes this folder for you.
3. Copy `plugins/_template/meta.json` next to it and fill it in. `file` is the name of your plugin file. `github` is YOUR GitHub user name: it must be the account that opens the pull request.
4. Optional: `screenshot.png` (under 1 MB).
5. Open a pull request. A check runs on it: valid file, no private keys, not too big. When it is merged, `index.json` is rebuilt by itself.

The app shows a "network" mark on a plugin that contains web addresses, and the owner reviews every pull request by hand.

Who owns a plugin: the GitHub account in its `meta.json`. Only that account can send changes to it, and the check on a pull request fails otherwise. Nobody but the maintainer changes the rest of the repository. To update your plugin, raise `version`: phones install an update only when the version is newer.
