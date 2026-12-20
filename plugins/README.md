# Adding a plugin

1. Make a folder `plugins/<slug>/` (lower case letters, digits and `-`).
2. Put your plugin file in it (`.json`, `.js`, `.lua` or `.zip` with `plugin.json` at the top).
3. Copy `plugins/_template/meta.json` next to it and fill it in. `file` is the name of your plugin file.
4. Optional: `screenshot.png` (under 1 MB).
5. Open a pull request. A check runs on it: valid file, under 2 MB, no private keys. When it is merged, `index.json` is rebuilt by itself.

The app shows a "network" mark on a plugin that contains web addresses, and the owner reviews every pull request by hand.
