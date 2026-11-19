local M = {}

local function notify(message, level)
    vim.notify(message, level or vim.log.levels.INFO, { title = "Changed range format" })
end

local function lines_text(lines)
    if #lines == 0 then
        return ""
    end
    return table.concat(lines, "\n") .. "\n"
end

local function changed_span(before, after)
    local prefix = 0
    local limit = math.min(#before, #after)
    while prefix < limit and before:byte(prefix + 1) == after:byte(prefix + 1) do
        prefix = prefix + 1
    end
    while prefix > 0 do
        local byte = before:byte(prefix + 1)
        if not byte or byte < 128 or byte >= 192 then
            break
        end
        prefix = prefix - 1
    end

    local suffix = 0
    while suffix < (#before - prefix) and suffix < (#after - prefix) do
        if before:byte(#before - suffix) ~= after:byte(#after - suffix) then
            break
        end
        suffix = suffix + 1
    end
    while suffix > 0 do
        local byte = before:byte(#before - suffix + 1)
        if not byte or byte < 128 or byte >= 192 then
            break
        end
        suffix = suffix - 1
    end
    return prefix, #before - suffix, #after - suffix
end

local function position_at(text, offset)
    local prefix = text:sub(1, offset)
    local _, row = prefix:gsub("\n", "")
    local last_newline = prefix:match("^.*()\n") or 0
    return row, offset - last_newline
end

local function apply_patch(bufnr, before, after)
    local hunks = vim.diff(lines_text(before), lines_text(after), { result_type = "indices" })
    for index = #hunks, 1, -1 do
        local old_start, old_count, new_start, new_count = unpack(hunks[index])
        if old_count > 0 and new_count > 0 then
            local old_chunk, new_chunk = {}, {}
            for line = old_start, old_start + old_count - 1 do
                table.insert(old_chunk, before[line])
            end
            for line = new_start, new_start + new_count - 1 do
                table.insert(new_chunk, after[line])
            end
            local old_text, new_text = table.concat(old_chunk, "\n"), table.concat(new_chunk, "\n")
            local first, old_end, new_end = changed_span(old_text, new_text)
            local first_row, first_col = position_at(old_text, first)
            local last_row, last_col = position_at(old_text, old_end)
            local replacement_text = new_text:sub(first + 1, new_end)
            local replacement = vim.split(replacement_text, "\n", { plain = true })
            if replacement_text == "" then
                replacement = {}
            end
            vim.api.nvim_buf_set_text(
                bufnr,
                old_start - 1 + first_row,
                first_col,
                old_start - 1 + last_row,
                last_col,
                replacement
            )
        else
            local replacement = {}
            for line = new_start, new_start + new_count - 1 do
                table.insert(replacement, after[line])
            end
            local start = old_count == 0 and old_start or old_start - 1
            vim.api.nvim_buf_set_lines(bufnr, start, start + old_count, false, replacement)
        end
    end
end

local function formatter_output(bufnr, lines, range, formatter_info)
    local runner = require("conform.runner")
    local err, output = runner.format_lines_sync(
        bufnr,
        formatter_info,
        2500,
        range,
        vim.deepcopy(lines),
        { exclusive = false, dry_run = true, undojoin = false }
    )
    if err then
        return nil, err.message or tostring(err)
    end
    local safe_output, output_error = M.validate_output(lines, output or {})
    if not safe_output then
        return nil, output_error
    end
    return output
end

function M.validate_output(input, output)
    if table.concat(output or {}, "\n"):match("^%s*$") and not table.concat(input, "\n"):match("^%s*$") then
        return nil, "formatter returned empty output for a non-empty buffer"
    end
    return true
end

local function format_ranges(bufnr, ranges, formatter_info, explicit_range)
    local before = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local changedtick = vim.api.nvim_buf_get_changedtick(bufnr)
    local current = vim.deepcopy(before)

    local ranges_to_apply = vim.deepcopy(ranges)
    table.sort(ranges_to_apply, function(left, right)
        return left.start_line > right.start_line
    end)
    for _, changed in ipairs(ranges_to_apply) do
        local range = explicit_range or M.range_for_lines(changed.start_line, changed.end_line, current)
        local output, format_error = formatter_output(bufnr, current, range, formatter_info)
        if not output then
            return false, format_error
        end
        if not M.changes_within_range(current, output, range) then
            return false, "formatter changed lines outside the requested range"
        end
        current = output
    end

    if not M.source_is_unchanged(bufnr, changedtick) then
        return false, "source buffer changed during formatting; no edits were applied"
    end
    if not vim.deep_equal(before, current) then
        apply_patch(bufnr, before, current)
    end
    return true
end

function M.source_is_unchanged(bufnr, changedtick)
    return vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_get_changedtick(bufnr) == changedtick
end

function M.range_for_lines(start_line, end_line, lines)
    return {
        start = { start_line + 1, 0 },
        ["end"] = { end_line + 1, #(lines[end_line + 1] or "") },
    }
end

function M.visual_rows(anchor, cursor)
    local first = math.min(anchor[2], cursor[2]) - 1
    local last = math.max(anchor[2], cursor[2]) - 1
    return { start_line = first, end_line = last }
end

function M.range_for_visual(anchor, cursor, mode, lines, selection)
    if mode == "V" then
        return M.range_for_lines(math.min(anchor[2], cursor[2]) - 1, math.max(anchor[2], cursor[2]) - 1, lines)
    end
    local regions = vim.fn.getregionpos(anchor, cursor, { type = mode, exclusive = selection == "exclusive" })
    local first = regions[1] and regions[1][1]
    local last = regions[#regions] and regions[#regions][2]
    if not first or not last then
        return nil
    end
    return {
        start = { first[2], math.max(0, first[3] - 1) },
        ["end"] = { last[2], last[3] },
    }
end

function M.changes_within_range(before, after, range)
    local before_text, after_text = lines_text(before), lines_text(after)
    if before_text == after_text then
        return true
    end
    local start, old_end = changed_span(before_text, after_text)
    local start_row, start_col = position_at(before_text, start)
    local end_row, end_col = position_at(before_text, old_end)
    local start_position = { start_row + 1, start_col }
    local end_position = { end_row + 1, end_col }
    local requested_start, requested_end = range.start, range["end"]
    local function less(left, right)
        return left[1] < right[1] or (left[1] == right[1] and left[2] < right[2])
    end
    return not less(start_position, requested_start) and not less(requested_end, end_position)
end

function M.validate_formatters(conform, formatter_names, bufnr)
    if #formatter_names == 0 then
        return false, "No available formatter is configured for this buffer"
    end

    for _, name in ipairs(formatter_names) do
        local config = conform.get_formatter_config(name, bufnr)
        if not config or not config.range_args then
            return false, ("Formatter `%s` does not support native range formatting"):format(name)
        end
    end
    return true
end

function M.format_visual(bufnr)
    if not bufnr or bufnr == 0 then
        bufnr = vim.api.nvim_get_current_buf()
    end
    local mode = vim.api.nvim_get_mode().mode
    if mode ~= "v" and mode ~= "V" and mode ~= "\22" then
        notify("Visual selection is no longer active", vim.log.levels.WARN)
        return false
    end

    if not require("config.save_policy").should_format_changed(bufnr) then
        local anchor = vim.fn.getpos("v")
        local cursor = vim.fn.getpos(".")
        local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
        local range = M.range_for_visual(anchor, cursor, mode, lines, vim.o.selection)
        if not range then
            notify("Visual selection range could not be determined", vim.log.levels.WARN)
            return false
        end
        require("conform").format({
            async = true,
            lsp_format = "never",
            range = range,
        })
        return true
    end

    if mode == "\22" then
        notify("Blockwise formatting is not supported", vim.log.levels.WARN)
        return false
    end
    if mode ~= "v" and mode ~= "V" then
        notify("Visual selection is no longer active", vim.log.levels.WARN)
        return false
    end

    local anchor = vim.fn.getpos("v")
    local cursor = vim.fn.getpos(".")
    local changed = M.visual_rows(anchor, cursor)
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local range = M.range_for_visual(anchor, cursor, mode, lines, vim.o.selection)
    if not range then
        notify("Visual selection range could not be determined", vim.log.levels.WARN)
        return false
    end
    local conform = require("conform")
    local formatter_info = conform.list_formatters_to_run(bufnr)
    if #formatter_info == 0 then
        notify("No formatter is configured for this Visual selection", vim.log.levels.WARN)
        return false
    end
    local ok, err = format_ranges(bufnr, { changed }, formatter_info, range)
    if not ok then
        notify("Visual formatting stopped: " .. err, vim.log.levels.WARN)
        return false
    end

    -- Range is computed from the live Visual positions and is also used by Conform
    -- through the formatter runner with the source buffer context.
    notify(("Formatted Visual selection %d-%d"):format(range.start[1], range["end"][1]))
    return true
end

function M.format_changed(bufnr)
    if not bufnr or bufnr == 0 then
        bufnr = vim.api.nvim_get_current_buf()
    end
    if not require("config.save_policy").should_format_changed(bufnr) then
        notify("Changed-range formatting is not enabled for this convention", vim.log.levels.WARN)
        return false
    end

    local source_changedtick = vim.api.nvim_buf_get_changedtick(bufnr)
    local ranges, range_error = require("config.change_ranges").get(bufnr)
    if not ranges then
        notify("Cannot determine changed lines: " .. range_error, vim.log.levels.WARN)
        return false
    end
    if #ranges == 0 then
        notify("No changed lines to format")
        return false
    end
    if not M.source_is_unchanged(bufnr, source_changedtick) then
        notify("Buffer changed while Git ranges were being calculated; no formatting was applied", vim.log.levels.WARN)
        return false
    end

    local conform = require("conform")
    local formatter_info = conform.list_formatters_to_run(bufnr)
    local formatter_names, available_formatters = {}, {}
    for _, formatter in ipairs(formatter_info) do
        if formatter.available then
            table.insert(formatter_names, formatter.name)
            table.insert(available_formatters, formatter)
        end
    end

    local valid, validation_error = M.validate_formatters(conform, formatter_names, bufnr)
    if not valid then
        notify(validation_error, vim.log.levels.WARN)
        return false
    end

    table.sort(ranges, function(left, right)
        return left.start_line > right.start_line
    end)
    local ok, err = format_ranges(bufnr, ranges, available_formatters)
    if not ok then
        notify("Changed-range formatting stopped: " .. err, vim.log.levels.WARN)
        return false
    end

    notify(("Formatted %d changed range%s"):format(#ranges, #ranges == 1 and "" or "s"))
    return true
end

return M
