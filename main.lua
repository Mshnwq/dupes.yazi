--- Dupes Plugin: jdupes runner for Yazi file manager
--- @since 26.9.1
--- @description Finds and manages duplicate files using jdupes

local M = {}

--- Domain of the search URL the results are shown in (search://Duplicates//<cwd>)
local SEARCH_DOMAIN = "Duplicates"

-- ============================================================================
-- STATE MANAGEMENT
-- ============================================================================

--- Thread-safe state setter
--- @param state table The global state object
--- @param key string State key to set
--- @param value any Value to store
local set_state = ya.sync(function(state, key, value) state[key] = value end)

--- Thread-safe state getter
--- @param state table The global state object
--- @param key string State key to retrieve
--- @return any The stored value
local get_state = ya.sync(function(state, key) return state[key] end)

--- Get current working directory from Yazi context
--- @return string Current working directory path
local get_cwd = ya.sync(function() return cx.active.current.cwd end)

--- Snapshot the active tab's id and sort preferences
--- @return table { tab = string, sort = table } where sort is the args of the `sort` action
local get_sort_pref = ya.sync(function()
	local p = cx.active.pref
	return {
		tab = tostring(cx.active.id.value),
		sort = {
			p.sort_by,
			reverse = p.sort_reverse,
			dir_first = p.sort_dir_first,
			sensitive = p.sort_sensitive,
			translit = p.sort_translit,
			fallback = p.sort_fallback,
		},
	}
end)

--- Whether a URL is the plugin's results view (`search://Duplicates//…`, `search://Duplicates:N:N//…`).
--- Matched on the string form: `url.spec` only exists since Yazi 26.8.
--- @param url Url
--- @return boolean
local function is_dupes_view(url) return tostring(url):find("^search://" .. SEARCH_DOMAIN .. "[:/]") ~= nil end

-- ============================================================================
-- DISPLAY FUNCTIONS
-- ============================================================================

--- Display duplicate files in Yazi's file list
--- @param cwd Url Current working directory
--- @param data table Parsed JSON data from jdupes output
--- @param mark boolean If true, marks every file after the first of each set (dry run, or a profile with `mark`)
--- @param opts table|nil { reverse = list the sets last-to-first, quiet = skip the result notification,
---   dry = label the notification as a dry run }
local function display_dupes(cwd, data, mark, opts)
	opts = opts or {}
	-- Validate input data structure
	if not data or not data.matchSets then
		ya.dbg("Invalid or missing matchSets in JSON data")
		ya.notify {
			title = "Dupes Plugin",
			content = "Invalid JSON data: no matchSets",
			level = "error",
			timeout = 5,
		}
		return
	end

	ya.dbg(string.format("Entering display_dupes, cwd: %s", cwd))

	-- Create unique ID for this file operation
	local id = ya.id("ft")
	-- into_search consumes its Url, so convert a copy and keep `cwd` usable
	local search = Url(cwd):into_search(SEARCH_DOMAIN)

	-- Save this tab's sort preferences once; M:setup restores them when the tab leaves the view
	local snap = get_sort_pref()
	local saved = get_state("saved_sort") or {}
	if not saved[snap.tab] then
		saved[snap.tab] = snap.sort
		set_state("saved_sort", saved)
	end

	-- Root the relative jdupes paths are shown against (see the Entity:prefix override)
	set_state("dupes_root", tostring(cwd))
	-- Whether this view shows deletion marks (dry run or `mark`); the Linemode marker pads only then
	set_state("view_marked", mark and true or false)

	-- Navigate to search view and initialize empty file list
	ya.emit("cd", { Url(search) })
	-- Keep the jdupes order: switch the tab to `sort none` now, before the part ops. The `done`
	-- op below marks the folder Loaded, and Yazi then re-sorts it (mgr:hidden runs first and uses
	-- the folder's own sorter). Sorters only change on Loaded folders, so an existing view (e.g.
	-- after `,a`) must get `none` here; a new search folder starts Loading with sorter `none`.
	ya.emit("sort", { "none" })
	ya.emit("update_files", {
		op = fs.op("part", { id = id, url = Url(search), files = {} }),
	})

	-- Helper function to create Cha object from template. Marked files keep a plain Cha too (the
	-- marks live in the `marked` state): with the dummy bit set, Yazi showed no image preview
	local function _cha(_cha)
		return Cha {
			kind = 0,
			mode = _cha.mode,
			len = _cha.len,
			dev = _cha.dev,
			gid = _cha.gid,
			uid = _cha.uid,
			atime = _cha.atime,
			btime = _cha.btime,
			ctime = _cha.ctime,
			mtime = _cha.mtime,
			perm = _cha.perm,
			nlink = 0,
		}
	end

	-- Build file list from duplicate sets; `marked` holds the URLs the Linemode marker shows
	local files, marked = {}, {}
	local sets = data.matchSets
	for k = 1, #sets do
		-- jdupes order, or its sets reversed; each set keeps its kept file first
		local i = opts.reverse and #sets - k + 1 or k
		local matchSet = sets[i]
		local dupe_set = string.format("dup-set-%02d", i)
		ya.dbg(string.format("Processing group: %s", dupe_set))

		-- Process each file in the duplicate set
		for j, fileObj in ipairs(matchSet.fileList) do
			-- jdupes scans `.` and prints relative paths. Join them onto the search URL, as Yazi's
			-- own search does: the file then belongs to the view, so a delete or rename in Yazi
			-- updates the view too. Its metadata comes from the real path.
			local rel = fileObj.filePath:gsub("^%./", "")
			local url = Url(search):join(rel)
			local cha = fs.cha(cwd:join(rel), true)

			if not cha then
				ya.dbg(string.format("[Dupes] Warning: Could not get file info for %s", url))
				goto continue
			end

			local file = File { url = url, cha = _cha(cha) }
			-- In mark mode, only mark duplicates (keep first file unmarked)
			if mark and j > 1 then
				marked[tostring(file.url)] = true
			end

			table.insert(files, file)
			ya.dbg(string.format("[Dupes] Added file %s", file.url))

			::continue::
		end
	end

	-- Set before the files arrive, so the first draw already shows the marks
	set_state("marked", marked)
	ya.emit("update_files", {
		op = fs.op("part", { id = id, url = Url(search), files = files }),
	})

	-- Finish loading; the folder's sorter is already `none` (see above), so the order stays
	local dir_cha = fs.cha(cwd, true)
	if dir_cha then
		local ok, op = pcall(fs.op, "done", { id = id, file = File { url = Url(search), cha = dir_cha } })
		if not ok then -- Yazi < 26.8: `done` takes { id, url, cha }
			op = fs.op("done", { id = id, url = Url(search), cha = fs.cha(cwd, true) })
		end
		ya.emit("update_files", { op = op })
	end

	if opts.quiet then
		return
	end

	-- Show notification with results
	local mode_text = opts.dry and " (DRY RUN)" or ""
	ya.notify {
		title = "Dupes Plugin",
		content = string.format("Found %d files%s", #files, mode_text),
		level = "info",
		timeout = 3,
	}
end

-- ============================================================================
-- FILE SAVING FUNCTIONS
-- ============================================================================

--- Save jdupes output to file (JSON or plain text)
--- @param cwd string Directory to save the file in
--- @param stdout string Raw output from jdupes
--- @param format string Output format: "json" or "txt"
--- @return boolean success True if file was saved successfully
local function save_output(cwd, stdout, format)
	-- Validate format
	format = format or "json"
	if format ~= "json" and format ~= "txt" then
		ya.err(string.format("Invalid format '%s', defaulting to 'json'", format))
		format = "json"
	end

	-- Construct file path
	local file_path = string.format("%s/dupes.%s", cwd, format)

	-- Attempt to write file
	local file, err = io.open(file_path, "w")
	if not file then
		ya.err(string.format("Failed to write dupes.%s to %s: %s", format, file_path, err or "unknown error"))
		ya.notify {
			title = "Dupes Plugin",
			content = string.format("Failed to save file: %s", err or "unknown error"),
			level = "error",
			timeout = 5,
		}
		return false
	end

	-- Write content and close
	file:write(stdout)
	file:close()

	-- Success notification
	ya.notify {
		title = "Dupes Plugin",
		content = string.format("Saved dupes.%s to %s", format, file_path),
		level = "info",
		timeout = 3,
	}

	return true
end

-- ============================================================================
-- COMMAND BUILDING AND VALIDATION
-- ============================================================================

--- Build final command arguments with proper flag handling
--- @param args table User-provided arguments
--- @param no_json boolean Whether to exclude JSON flag
--- @return table Final argument list
local function build_command_args(args, no_json)
	-- Check if JSON flag already exists
	local has_j_flag = false
	for _, arg in ipairs(args) do
		if arg:match("^%-[^-]*j") or arg == "-j" then
			has_j_flag = true
			break
		end
	end

	-- Build final argument list
	local final_args = {}

	-- Add JSON flag if needed and not disabled
	if not has_j_flag and not no_json then
		table.insert(final_args, "-j")
	end

	-- Add all user arguments
	for _, arg in ipairs(args) do
		table.insert(final_args, arg)
	end

	return final_args
end

--- Execute shell command with proper error handling
--- @param cmdline string Base command (e.g., "jdupes")
--- @param args table Command arguments
--- @return table Command result with status, stdout, stderr
local function execute_command(cmdline, args)
	local argstr = table.concat(args, " ")
	local full_cmd = string.format("%s . %s 2>&1", cmdline, argstr)

	ya.dbg(string.format("Executing: %s", full_cmd))

	local cmd = Command(get_state("shell")):arg({ "-c", full_cmd }):stdout(Command.PIPED):stderr(Command.PIPED):output()

	-- Log execution results
	ya.dbg(string.format("Exit code: %s", tostring(cmd.status.code)))

	if cmd.stdout and #cmd.stdout > 0 then
		ya.dbg(string.format("STDOUT length: %d bytes", #cmd.stdout))
	end

	if cmd.stderr and #cmd.stderr > 0 then
		ya.err(string.format("STDERR:\n%s", cmd.stderr))
	end

	return cmd
end

-- ============================================================================
-- CORE EXECUTION FUNCTION
-- ============================================================================

--- Execute jdupes with given profile configuration
--- @param profile_name string Name of the profile being run
--- @param conf table Configuration with cmdline and args
--- @param save_to_file boolean Whether to save output to file
--- @param no_display boolean Whether to skip displaying results in Yazi
--- @param no_json boolean Whether to output plain text instead of JSON
local function run_dupes(profile_name, conf, save_to_file, no_display, no_json)
	-- Validate configuration
	if not conf then
		ya.err(string.format("ERROR: Profile '%s' configuration is nil!", profile_name))
		return
	end

	if not conf.cmdline then
		ya.err(string.format("ERROR: Profile '%s' missing cmdline", profile_name))
		return
	end

	-- Extract configuration with defaults
	local cmdline = conf.cmdline
	local args = conf.args or {}
	save_to_file = save_to_file or false
	no_display = no_display or false
	no_json = no_json or false

	-- Build command arguments
	local final_args = build_command_args(args, no_json)

	-- Execute command
	-- Real directory, also when re-run from inside the results view (a search:// URL)
	local cwd = Url(tostring(get_cwd().path))
	local cmd = execute_command(cmdline, final_args)

	-- Handle command results
	if cmd.status.success then
		-- Save output to file if requested
		if save_to_file then
			local format = no_json and "txt" or "json"
			save_output(cwd, cmd.stdout, format)
		end

		-- Display results in Yazi unless suppressed
		if not no_display and not no_json then
			local parsed_data = ya.json_decode(cmd.stdout)
			if parsed_data then
				local is_dry_run = (profile_name == "dry")
				-- Dry runs always mark; other profiles only with `mark = true` (profile or global)
				local mark = is_dry_run or conf.mark == true
				display_dupes(cwd, parsed_data, mark, { dry = is_dry_run })
				-- Cached for the `order` profile, which redraws the view without rescanning
				set_state("last_run", { stdout = cmd.stdout, mark = mark, root = tostring(cwd) })
			else
				ya.err("Failed to parse JSON output from jdupes")
				ya.notify {
					title = "Dupes Plugin",
					content = "Failed to parse command output",
					level = "error",
					timeout = 5,
				}
				return
			end
		end

		-- Success notification
		ya.notify {
			title = "Dupes Plugin",
			content = string.format("Profile '%s' completed successfully", profile_name),
			level = "info",
			timeout = 3,
		}
	else
		-- Error notification with details
		local error_msg = cmd.stderr or "(no error details available)"
		ya.notify {
			title = "Dupes Plugin",
			content = string.format("Command failed:\n%s", error_msg),
			level = "error",
			timeout = 5,
		}
	end
end

-- ============================================================================
-- PROFILE HANDLING
-- ============================================================================

--- Create dry-run configuration from apply profile
--- @param apply_conf table Apply profile configuration
--- @return table Dry-run configuration
local function create_dry_config(apply_conf)
	local dry_args = {}

	-- Copy all arguments except destructive ones
	for _, arg in ipairs(apply_conf.args) do
		if arg ~= "-d" and arg ~= "--delete" then
			table.insert(dry_args, arg)
		else
			ya.dbg(string.format("Excluded destructive flag: %s", arg))
		end
	end

	return {
		cmdline = apply_conf.cmdline,
		args = dry_args,
	}
end

--- Parse custom arguments from user input
--- @param input string Space-separated argument string
--- @return table Parsed arguments
local function parse_custom_args(input)
	local args = {}
	for arg in input:gmatch("%S+") do
		table.insert(args, arg)
	end
	return args
end

-- ============================================================================
-- UTILITY FUNCTIONS
-- ============================================================================

--- Recursively dump table contents for debugging
--- @param tbl table Table to dump
--- @param indent number Current indentation level
--- @return table Array of formatted lines
local function dump_table(tbl, indent)
	indent = indent or 0
	local lines = {}
	local prefix = string.rep("  ", indent)

	for k, v in pairs(tbl or {}) do
		if type(v) == "table" then
			table.insert(lines, string.format("%s%s = {", prefix, tostring(k)))
			for _, line in ipairs(dump_table(v, indent + 1)) do
				table.insert(lines, line)
			end
			table.insert(lines, string.format("%s},", prefix))
		else
			table.insert(lines, string.format("%s%s = %q,", prefix, tostring(k), tostring(v)))
		end
	end

	return lines
end

--- A profile's own value, else the global one (`false` is kept: `a ~= nil and a or b` would drop it)
--- @param own any Profile value, nil when unset
--- @param global any Global value
--- @return any
local function pick(own, global)
	if own == nil then
		return global
	end
	return own
end

--- Count table entries
--- @param tbl table Table to count
--- @return number Number of entries
local function count_table(tbl)
	local count = 0
	for _ in pairs(tbl or {}) do
		count = count + 1
	end
	return count
end

-- ============================================================================
-- PLUGIN LIFECYCLE FUNCTIONS
-- ============================================================================

--- Initialize the plugin with user configuration
--- Called from yazi/init.lua
--- @param opts table Configuration options
function M:setup(opts)
	opts = opts or {}

	-- Set global options with defaults
	set_state("save_op", opts.save_op or false)
	set_state("auto_confirm", opts.auto_confirm or false)
	-- Show the dry-run marks in every profile's view (profiles can override it with their own `mark`)
	set_state("mark", opts.mark or false)
	set_state("cmdline", "jdupes")
	set_state("shell", "bash")

	ya.dbg("Dupes Plugin Setup: Starting profile processing")

	local t = th.dupes or {}
	local mark_style = t.mark_style and ui.Style(t.mark_style) or ui.Style():fg("red")
	local mark_sign = t.mark_sign or "X"

	-- Process and store user-defined profiles
	local profiles = {}
	if opts.profiles then
		for profile_name, profile_conf in pairs(opts.profiles) do
			-- Validate profile configuration
			if not profile_conf then
				ya.err(string.format("Profile '%s' has nil configuration, skipping", profile_name))
			else
				local profile = {
					cmdline = profile_conf.cmdline or get_state("cmdline"),
					args = profile_conf.args or {},
					-- Profile-specific save_op overrides global setting
					save_op = pick(profile_conf.save_op, get_state("save_op")),
					-- Mark what a dry run would delete (first file of each set kept); display only
					mark = pick(profile_conf.mark, get_state("mark")),
				}
				profiles[profile_name] = profile

				-- Log detailed profile configuration
				local profile_lines = dump_table(profile)
				ya.dbg(string.format("Setup profile '%s':\n%s", tostring(profile_name), table.concat(profile_lines, "\n")))
			end
		end
	else
		ya.dbg("Dupes Plugin Setup: No profiles provided in opts.profiles")
	end

	set_state("profiles", profiles)

	-- Log summary
	local profile_count = count_table(profiles)
	ya.dbg(string.format("Dupes Plugin Setup: Complete with %d profiles", profile_count))

	-- Restore a tab's sort preferences (saved by display_dupes) once it leaves the results view
	ps.sub("cd", function(body)
		local saved = get_state("saved_sort")
		local key = tostring(body.tab)
		if not saved or not saved[key] then
			return
		end
		local tab = cx.active
		if tostring(tab.id.value) ~= key or is_dupes_view(tab.current.cwd) then
			return
		end
		ya.emit("sort", saved[key])
		saved[key] = nil
		set_state("saved_sort", saved)
	end)

	-- Register custom linemode to show deletion markers. Default order 1500 puts the marker right of
	-- the built-in linemode (size, mtime, ...: order 1000) and left of the padding (order 2000)
	local mark_blank = string.rep(" ", ui.Line(mark_sign):width())
	Linemode:children_add(function(self)
		-- Only plugin-built files (nlink = 0) in a marked view can carry a mark
		if self._file.cha.nlink ~= 0 or not get_state("view_marked") then
			return ""
		end
		local marked = get_state("marked")
		if not (marked and marked[tostring(self._file.url)]) then
			-- Unmarked file in a marked view: blank of the marker's width, so the column stays aligned
			return " " .. mark_blank
		elseif self._file.is_hovered then
			-- Hovered marker
			return ui.Line { " ", ui.Span(mark_sign):style(ui.Style():bg("black")) }
		else
			-- Non-hovered marker
			return ui.Line({ " ", mark_sign }):style(mark_style)
		end
	end, opts.order or 1500)

	function Entity:prefix()
		local prefix
		if self._file.cha.nlink == 0 then
			-- Plugin-built file (nlink = 0): show its parent directory, relative to the scan root.
			-- `url.path` is the real path, also for the search-view URLs the plugin builds.
			prefix = tostring(self._file.url.path):match("^(.*)/[^/]+$") or ""
			local root = get_state("dupes_root")
			if root and (prefix == root or prefix:sub(1, #root + 1) == root .. "/") then
				prefix = "." .. prefix:sub(#root + 1)
			end
		else
			prefix = self._file:prefix() or ""
		end
		return prefix ~= "" and prefix .. "/" or ""
	end

	-- TODO: remove search
	-- function Header:cwd() return "" end
end

--- Main entry point when plugin is invoked
--- @param job string|table Profile name or job configuration
function M:entry(job)
	-- Exit visual mode if active
	ya.emit("escape", { visual = true })

	-- Parse profile name from job argument
	local profile_name = "interactive" -- default profile
	if type(job) == "string" then
		profile_name = job
	elseif type(job) == "table" then
		profile_name = (type(job.args) == "table" and job.args[1])
			or (type(job.args) == "string" and job.args)
			or "interactive"
	end

	ya.dbg(string.format("== Invoked profile: %s ==", profile_name))

	-- ========================================================================
	-- SPECIAL PROFILE: override
	-- Allows user to input custom jdupes arguments interactively
	-- ========================================================================
	if profile_name == "override" then
		ya.dbg("INFO: Waiting for custom input")

		local ov_args, ok = ya.input {
			title = "Dupes Override - Enter custom args",
			value = "-j",
			pos = { "top-center", y = 3, w = 45 },
		}

		if ok ~= 1 then
			ya.dbg("Override cancelled by user")
			return
		end

		-- Parse and execute custom arguments
		local p_args = parse_custom_args(ov_args)
		run_dupes("override", {
			cmdline = get_state("cmdline"),
			args = p_args,
			mark = get_state("mark"),
		}, get_state("save_op"))
		return
	end

	-- ========================================================================
	-- SPECIAL PROFILE: order
	-- Puts the results view back in jdupes order after sorting it; `--reverse` lists the sets
	-- last-to-first. Redraws from the cached last run, no rescan
	-- ========================================================================
	if profile_name == "order" then
		local reverse = type(job) == "table" and type(job.args) == "table" and job.args.reverse == true
		local last = get_state("last_run")
		local cwd = get_cwd()
		if not last or not is_dupes_view(cwd) or tostring(cwd.path) ~= last.root then
			ya.notify {
				title = "Dupes Plugin",
				content = "Not in a duplicates view",
				level = "warn",
				timeout = 3,
			}
			return
		end

		display_dupes(Url(last.root), ya.json_decode(last.stdout), last.mark, { reverse = reverse, quiet = true })
		return
	end

	-- ========================================================================
	-- SPECIAL PROFILE: dry
	-- Inherits 'apply' profile but removes destructive flags for preview
	-- ========================================================================
	if profile_name == "dry" then
		local profiles = get_state("profiles")
		local apply_conf = profiles["apply"]

		if not apply_conf then
			ya.notify {
				title = "Dupes Plugin",
				content = "Cannot run dry: 'apply' profile missing.",
				level = "error",
				timeout = 4,
			}
			return
		end

		-- Create dry-run configuration
		local dry_conf = create_dry_config(apply_conf)
		dry_conf.save_op = apply_conf.save_op

		run_dupes("dry", dry_conf, dry_conf.save_op)
		return
	end

	-- ========================================================================
	-- REGULAR PROFILE EXECUTION
	-- ========================================================================
	local profiles = get_state("profiles")
	local conf = profiles[profile_name]

	if not conf then
		ya.err(string.format("ERROR: Profile '%s' not found", profile_name))
		ya.notify {
			title = "Dupes Plugin",
			content = string.format("Profile not found: %s", profile_name),
			level = "error",
			timeout = 3,
		}
		return
	end

	-- ========================================================================
	-- SPECIAL PROFILE: apply
	-- Destructive operation - requires confirmation and runs dry preview first
	-- ========================================================================
	if profile_name == "apply" then
		local body = ui.Text {
			ui.Line(""),
			ui.Line("This will DELETE duplicate files!"):style(ui.Style():fg("red")),
			ui.Line("If unsure, try dry run first"):style(th.confirm.content),
			ui.Line(""),
		}
		-- Check for auto-confirm or prompt user
		local apply_confirm = get_state("auto_confirm")
			or ya.confirm {
				pos = { "center", y = -8, w = 36, h = 8 },
				title = "Confirm Deduplication operation?",
				body = body,
			}

		if not apply_confirm then
			ya.dbg("Apply cancelled by user")
			ya.notify {
				title = "Dupes Plugin",
				content = "Operation cancelled",
				level = "info",
				timeout = 3,
			}
			return
		end

		ya.dbg("Apply confirmed by user")

		-- Started from the results view: stay in it and show the operation. The dry run below is
		-- displayed (files to delete marked), and the view is redrawn after the deletion, so the
		-- deleted files drop out of it. From a normal folder both runs stay silent, as before
		local in_view = is_dupes_view(get_cwd())

		-- First, run the dry-run preview (saved as JSON with save_op)
		local dry_conf = create_dry_config(conf)
		run_dupes("dry", dry_conf, conf.save_op, not in_view)

		-- Then execute actual deletion
		run_dupes(profile_name, conf, conf.save_op, true, true) -- no_display, no_json

		if in_view then
			-- Redraw from the dry run's output: files that no longer exist are skipped, so only the
			-- kept file of each set remains
			local last = get_state("last_run")
			if last then
				display_dupes(Url(last.root), ya.json_decode(last.stdout), last.mark, { quiet = true })
			end
		end
		return
	end

	-- ========================================================================
	-- STANDARD PROFILE EXECUTION
	-- For 'interactive' and other custom profiles
	-- ========================================================================
	run_dupes(profile_name, conf, conf.save_op)
end

return M
