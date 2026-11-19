local M = {}

local function run_git(cwd, args)
    local command = { "git", "--literal-pathspecs", "-C", cwd }
    vim.list_extend(command, args)
    local ok, process = pcall(vim.system, command, { text = true })
    if not ok then
        return nil, tostring(process), nil
    end
    local result = process:wait()
    if result.code ~= 0 then
        return nil, vim.trim(result.stderr ~= "" and result.stderr or result.stdout), result.code
    end
    return result.stdout
end

local function split_lines(text)
    if text == "" then
        return {}
    end
    local lines = vim.split(text, "\n", { plain = true })
    if text:sub(-1) == "\n" then
        table.remove(lines)
    end
    return lines
end

local function lines_text(lines)
    if #lines == 0 then
        return ""
    end
    -- A terminal newline on both sides prevents vim.diff from treating an appended
    -- buffer line as a change to the existing last line as well.
    return table.concat(lines, "\n") .. "\n"
end

local function merge_ranges(ranges)
    table.sort(ranges, function(left, right)
        return left.start_line < right.start_line
    end)

    local merged = {}
    for _, range in ipairs(ranges) do
        local previous = merged[#merged]
        if previous and range.start_line <= previous.end_line + 1 then
            previous.end_line = math.max(previous.end_line, range.end_line)
        else
            table.insert(merged, { start_line = range.start_line, end_line = range.end_line })
        end
    end
    return merged
end

local function add_range(ranges, start_line, count, line_count)
    if line_count == 0 then
        return
    end

    local first = math.max(0, start_line - 1)
    local last = count > 0 and math.min(line_count - 1, first + count - 1) or first
    first = math.min(first, line_count - 1)
    if last >= first then
        table.insert(ranges, { start_line = first, end_line = last })
    end
end

local function source_path_for_rename(name_status, relative)
    local entries = vim.split(name_status, "\0", { plain = true, trimempty = true })
    local index = 1
    while index <= #entries do
        local status = entries[index]
        index = index + 1
        if status:match("^[RC]") then
            local old_path, new_path = entries[index], entries[index + 1]
            index = index + 2
            if new_path == relative then
                return old_path
            end
        else
            local path = entries[index]
            index = index + 1
            if status == "A" and path == relative then
                return false
            end
        end
    end
    return relative
end

function M.get(bufnr)
    bufnr = bufnr or 0
    local path = vim.api.nvim_buf_get_name(bufnr)
    if path == "" then
        return nil, "current buffer has no file path"
    end
    path = vim.fs.normalize(path, { expand_env = false })

    local worktree_entry = vim.uv.fs_lstat(path)
    if worktree_entry and worktree_entry.type == "link" then
        return nil, "changed-line formatting does not support symlinks"
    end

    local directory = vim.fn.fnamemodify(path, ":h")
    local root, root_error = run_git(directory, { "rev-parse", "--show-toplevel" })
    if not root then
        return nil, "cannot locate Git root: " .. root_error
    end
    root = vim.fs.normalize(vim.trim(root))

    local prefix = root .. "/"
    if path:sub(1, #prefix) ~= prefix then
        return nil, "buffer path is outside its Git root"
    end
    local relative = path:sub(#prefix + 1)
    if relative == "" then
        return nil, "buffer path does not identify a file"
    end

    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local line_count = #lines
    local tracked, tracked_error, tracked_code = run_git(root, { "ls-files", "--error-unmatch", "--", relative })
    if not tracked then
        if tracked_code == 1 then
            return { { start_line = 0, end_line = math.max(line_count - 1, 0) } }
        end
        return nil, "cannot inspect Git index: " .. tracked_error
    end

    local index_entry, index_error = run_git(root, { "ls-files", "--stage", "-z", "--", relative })
    if not index_entry then
        return nil, "cannot inspect Git entry mode: " .. index_error
    end
    local mode = index_entry:match("^(%d+) ")
    if mode == "120000" then
        return nil, "changed-line formatting does not support tracked symlinks"
    end

    if vim.bo[bufnr].fileencoding ~= "" and vim.bo[bufnr].fileencoding:lower() ~= "utf-8" then
        return nil, "changed-line formatting requires UTF-8 buffer encoding"
    end

    local attributes, attributes_error = run_git(root, {
        "check-attr",
        "-z",
        "filter",
        "working-tree-encoding",
        "ident",
        "--",
        relative,
    })
    if not attributes then
        return nil, "cannot inspect Git file attributes: " .. attributes_error
    end
    local attr_values = vim.split(attributes, "\0", { plain = true, trimempty = true })
    for index = 3, #attr_values, 3 do
        if attr_values[index] ~= "unspecified" and attr_values[index] ~= "unset" then
            return nil, "changed-line formatting does not support Git content transforms"
        end
    end

    local head, head_error, head_code = run_git(root, { "rev-parse", "--verify", "--quiet", "HEAD" })
    if not head then
        if head_code == 1 then
            return { { start_line = 0, end_line = math.max(line_count - 1, 0) } }
        end
        return nil, "cannot determine Git HEAD: " .. head_error
    end

    local name_status, status_error = run_git(root, {
        "diff",
        "--cached",
        "--name-status",
        "-z",
        "--find-renames",
        "HEAD",
    })
    if not name_status then
        return nil, "cannot inspect Git changes: " .. status_error
    end

    local baseline_path = source_path_for_rename(name_status, relative)
    local baseline_lines = {}
    if baseline_path then
        local baseline, baseline_error = run_git(root, { "show", "HEAD:" .. baseline_path })
        if not baseline then
            return nil, "cannot read Git baseline: " .. baseline_error
        end
        if baseline:find("\0", 1, true) then
            return nil, "changed-line formatting does not support binary files"
        end
        if baseline:sub(1, 3) == "\239\187\191" and not ((lines[1] or ""):sub(1, 3) == "\239\187\191") then
            baseline = baseline:sub(4)
        end
        if vim.bo[bufnr].fileformat == "dos" then
            baseline = baseline:gsub("\r\n", "\n")
        elseif vim.bo[bufnr].fileformat == "mac" then
            baseline = baseline:gsub("\r", "\n")
        end
        baseline_lines = split_lines(baseline)
    end

    if baseline_lines[1] == nil and #lines == 1 and lines[1] == "" then
        return {}
    end
    local indices = vim.diff(lines_text(baseline_lines), lines_text(lines), { result_type = "indices" })
    local ranges = {}
    for _, hunk in ipairs(indices) do
        add_range(ranges, hunk[3], hunk[4], line_count)
    end
    return merge_ranges(ranges)
end

function M.contains(ranges, zero_based_line)
    for _, range in ipairs(ranges or {}) do
        if zero_based_line >= range.start_line and zero_based_line <= range.end_line then
            return true
        end
    end
    return false
end

return M
