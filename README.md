# Dupes Plugin for Yazi

Duplicate files plugin for [Yazi](https://github.com/sxyazi/yazi) file manager, leveraging [jdupes](https://codeberg.org/jbruchon/jdupes) for fast and efficient duplicate detection.

> [!NOTE]
> Built for Yazi v26.9.1; also tested on v26.8.15 and v26.5.6.

<!-- rumdl-disable-next-line MD034 -->
<!-- A bare URL is what GitHub embeds as a video player. -->
<https://github.com/user-attachments/assets/9a0c4fac-0799-40a6-bf9c-f21260144189>

## Features

- **Fast Duplicate Detection** - Uses jdupes for high-performance scanning
- **Visual Preview** - See duplicates directly in Yazi with deletion markers
- **Dry Run Mode** - Preview what will be deleted before applying changes
- **Profile System** - Define custom scanning or override profiles for different use cases
- **Export Results** - Save scan results to JSON or text files
- **Safe by Default** - Confirmation required for destructive operations

## Requirements

- [Yazi](https://github.com/sxyazi/yazi) file manager (v26.9.1; v26.5.6 or newer works)
- [jdupes](https://codeberg.org/jbruchon/jdupes) command-line tool

## Installation

**Using yazi package manager:**

```sh
ya pkg add mshnwq/dupes
```

**Using nix home-manager (nixpkgs, recommended):**

```nix
{ pkgs, ... }: {
  programs.yazi = {
    enable = true;
    plugins = {
      # jdupes is self contained within
      dupes = pkgs.yaziPlugins.dupes
    };
  };
}
```

**Using nix home-manager (github):**

```nix
{ pkgs, ... }: {
  home.packages = with pkgs; [ jdupes ];
  programs.yazi = {
    enable = true;
    plugins = {
      dupes = pkgs.fetchFromGitHub {
        owner = "mshnwq";
        repo = "dupes.yazi";
        rev = "";
        hash = "";
      };
    };
  };
}
```

**Manual installation:**

```sh
git clone https://github.com/mshnwq/dupes.yazi.git ~/.config/yazi/plugins/dupes.yazi
```

## Usage

Configuration in `~/.config/yazi/init.lua`:

```lua
th.dupes = th.dupes or {}
-- Dry-run deletion mark (defaults: red "X")
th.dupes.mark_style = ui.Style():fg("blue")
th.dupes.mark_sign = "X"

require("dupes"):setup {
	-- Global settings
	save_op = false,        -- Save results to file by default
	-- auto_confirm = true, -- Skip confirmation for apply (use with caution!)
	
	profiles = {
		-- Interactive mode: recursively scan and display duplicates
		interactive = {
			args = { "-r" },
		},
		-- Apply mode: recursively scan and DELETE duplicates
		apply = {
			args = { "-r", "-N", "-d" },
			save_op = true,  -- Save results before deletion
		},
		-- Custom profile example (uncomment to use)
		-- custom = {
		-- 	args = { "-r", "-s", },  -- Your custom jdupes flags
		-- },
	},
}
```

Keybindings in `~/.config/yazi/keymap.toml`:

```toml
[[mgr.prepend_keymap]]
on = ["<A-j>", "i"]
run = "plugin dupes interactive"
desc = "Run dupes interactive"

[[mgr.prepend_keymap]]
on = ["<A-j>", "o"]
run = "plugin dupes override"
desc = "Run dupes override"

[[mgr.prepend_keymap]]
on = ["<A-j>", "d"]
run = "plugin dupes dry"
desc = "Run dupes dry"

[[mgr.prepend_keymap]]
on = ["<A-j>", "a"]
run = "plugin dupes apply"
desc = "Run dupes apply"

# Inside the results view: back to jdupes order after sorting (,J lists the sets in reverse)
[[mgr.prepend_keymap]]
on = [",", "j"]
run = "plugin dupes order"
desc = "Dupes: jdupes order"

[[mgr.prepend_keymap]]
on = [",", "J"]
run = "plugin dupes 'order --reverse'"
desc = "Dupes: jdupes order, sets reversed"

# [[mgr.prepend_keymap]]
# on = ["<A-J>", "c"]
# run = "plugin dupes custom"
# desc = "Run dupes custom"
```

### Profiles

#### Interactive Mode

Scans for duplicates and displays them in Yazi. Safe to use - no files are deleted.

```lua
interactive = {
	args = { "-r" },  -- Recursive scan
	-- mark = true,   -- Optional: mark files like a dry run does (nothing is deleted)
}
```

With `mark = true` the view shows the same marks as a dry run: the first file of each set is kept,
the rest are marked. Off by default.

#### Dry Run Mode (inherits apply mode)

Shows what **would** be deleted using the same settings as apply mode. Files marked 'X' will be deleted. The first file in each duplicate set is kept.

- Normal files: displayed normally (will be kept)
- Files marked 'X': will be deleted

The mark (`th.dupes.mark_sign`, styled by `th.dupes.mark_style`) sits right of the linemode value
(size, mtime, ...: `104.3K X`), and unmarked rows are padded so the column stays aligned.

#### Apply Mode

**DESTRUCTIVE OPERATION** - Permanently deletes duplicate files.

```lua
apply = {
	args = { "-r", "-N", "-d" },
	save_op = true,  -- Saves results to dupes.json
}
```

Run from inside the results view (for example after a dry run), apply stays in the view: it shows
the dry-run marks, deletes, then redraws the view, which then lists only the kept file of each set.

#### Override Mode

Opens an input dialog where you can enter custom jdupes arguments for one-time scans.

**Example inputs:**

- `-r -s` - Recursive, follow symlinks

### Result order

Results always open in jdupes order: each duplicate set together, the kept file first. Any sort key
works inside the results view; `plugin dupes order` (`,j` above) puts the jdupes order back without
rescanning, and `plugin dupes 'order --reverse'` (`,J`) lists the sets last-to-first. Your previous
sort settings come back when you leave the view.

Deleting or renaming a file inside the view (`d`, `D`, `r`) updates the view. On Yazi older than 26.8,
a file in a subdirectory of the scanned folder stays listed until the view is redrawn (`,j` or a new scan).

## Configuration Options

### Global Settings

```lua
require("dupes"):setup {
	save_op = false,        -- Default: don't save results to file
	auto_confirm = false,   -- Default: prompt before deletion
	mark = false,           -- Default: only dry runs show marks; true marks every profile's view
	order = 1500,           -- Default: Linemode order of the dry-run mark (right of the
	                        -- linemode value at 1000; use < 1000 to put it on the left)
	profiles = {
		-- Your profiles here
	},
}
```

### Profile Settings

Each profile can have:

```lua
profile_name = {
	args = { "-r", "-N" },  -- jdupes command arguments
	save_op = true,         -- Override global save_op for this profile
	mark = true,            -- Override global mark: show dry-run marks in this profile's view
}
```

### Common jdupes Flags

| Flag | Description |
|------|-------------|
| `-r` | Recursive search in subdirectories |
| `-d` | **DELETE duplicates (DESTRUCTIVE!)** |
| `-j` | JSON output (added by plugin) |
| `-s` | Follows symbolic links |

See `jdupes --help` for complete flag list.

## Custom Examples

### Example: Find duplicates in current directory only

```lua
shallow = {
	args = {},  -- No -r flag, current directory only
}
```

## Output Files

When `save_op = true`, results are saved to:

- **dupes.json** - JSON format
- **dupes.txt** - Text format (when destructive)

Files are saved in the scanned directory (also when a scan is re-run from inside the results view).

## License

This plugin is MIT-licensed. For more information check the [LICENSE](LICENSE) file.

## Credits

- [Yazi](https://github.com/sxyazi/yazi) file manager
- [jdupes](https://codeberg.org/jbruchon/jdupes) for duplicate detection
- [boydaihungst](https://github.com/boydaihungst) for help on Yazi's [Discord](https://discord.gg/qfADduSdJu) channel

## See Also

- [jdupes Documentation](https://codeberg.org/jbruchon/jdupes)
- [Yazi Plugins](https://yazi-rs.github.io/docs/plugins/overview)
