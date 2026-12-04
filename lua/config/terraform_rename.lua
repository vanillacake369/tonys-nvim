local M = {}

local function notify(message, level)
    vim.notify(message, level or vim.log.levels.WARN, { title = "Terraform Rename" })
end

local function valid_identifier(name)
    return type(name) == "string" and name:match("^[%a_][%w_%-]*$") ~= nil
end

local function canonical_path(path)
    return vim.uv.fs_realpath(path) or vim.fs.normalize(path)
end

local function buffer_for_path(path)
    path = canonical_path(path)
    local bufnr = vim.fn.bufnr(path)
    if bufnr ~= -1 and vim.api.nvim_buf_is_loaded(bufnr) then
        return bufnr
    end
    for _, candidate_bufnr in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_loaded(candidate_bufnr) then
            local buf_path = vim.api.nvim_buf_get_name(candidate_bufnr)
            if buf_path ~= "" and canonical_path(buf_path) == path then
                return candidate_bufnr
            end
        end
    end
end

local function brace_delta(line, state)
    local delta, index = 0, 1
    while index <= #line do
        local char, next_char = line:sub(index, index), line:sub(index + 1, index + 1)
        if state.heredoc then
            if line:match("^%s*" .. vim.pesc(state.heredoc) .. "%s*$") then
                state.heredoc = nil
            end
            return delta
        elseif state.block_comment then
            if char == "*" and next_char == "/" then
                state.block_comment = false
                index = index + 2
            else
                index = index + 1
            end
        elseif state.quoted then
            if state.escaped then
                state.escaped = false
            elseif char == "\\" then
                state.escaped = true
            elseif char == '"' then
                state.quoted = false
            end
            index = index + 1
        elseif char == '"' then
            state.quoted = true
            index = index + 1
        elseif char == "#" or (char == "/" and next_char == "/") then
            break
        elseif char == "/" and next_char == "*" then
            state.block_comment = true
            index = index + 2
        elseif char == "<" and line:sub(index, index + 1) == "<<" then
            local marker = line:sub(index + 2):match("^%-?([%a_][%w_]*)")
            if marker then
                state.heredoc = marker
                return delta
            end
            index = index + 2
        elseif char == "{" then
            delta, index = delta + 1, index + 1
        elseif char == "}" then
            delta, index = delta - 1, index + 1
        else
            index = index + 1
        end
    end
    state.quoted, state.escaped = false, false
    return delta
end

local function declarations_in(lines)
    local declarations = {}
    local depth, locals_depth = 0, nil
    local state = {}
    for index, current in ipairs(lines) do
        if state.heredoc then
            brace_delta(current, state)
        else
            local variable_name = not state.block_comment and current:match('^%s*variable%s+"([%a_][%w_%-]*)"')
            if variable_name then
                local start_col = assert(current:find(variable_name, 1, true)) - 1
                declarations[#declarations + 1] = {
                    kind = "variable",
                    name = variable_name,
                    line = index - 1,
                    start_col = start_col,
                }
            end
            if not state.block_comment and depth == 0 and current:match("^%s*locals%s*{") then
                locals_depth = depth + 1
            end
            local local_name = not state.block_comment and current:match("^%s*([%a_][%w_%-]*)%s*=")
            if locals_depth and depth == locals_depth and local_name then
                local start_col = assert(current:find(local_name, 1, true)) - 1
                declarations[#declarations + 1] = {
                    kind = "local",
                    name = local_name,
                    line = index - 1,
                    start_col = start_col,
                }
            end
            depth = depth + brace_delta(current, state)
            if locals_depth and depth < locals_depth then
                locals_depth = nil
            end
        end
    end
    return declarations
end

local function declaration_at(lines, row)
    for _, declaration in ipairs(declarations_in(lines)) do
        if declaration.line == row then
            return declaration
        end
    end
end

local function lines_for_path(path)
    local bufnr = buffer_for_path(path)
    if bufnr then
        return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    end
    local file = io.open(path, "r")
    if not file then
        return nil
    end
    local lines = {}
    for line in file:lines() do
        lines[#lines + 1] = line
    end
    file:close()
    return lines
end

local function lines_for_uri(uri)
    return lines_for_path(vim.uri_to_fname(uri))
end

local function module_has_declaration(uri, kind, name)
    local target_path = vim.uri_to_fname(uri)
    local target_dir = canonical_path(vim.fs.dirname(target_path))
    local paths = {}
    for _, pattern in ipairs({ "*.tf", "*.tf.json" }) do
        for _, path in ipairs(vim.fn.globpath(target_dir, pattern, false, true)) do
            paths[canonical_path(path)] = path
        end
    end
    paths[canonical_path(target_path)] = target_path
    for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_loaded(bufnr) and vim.bo[bufnr].filetype == "terraform" then
            local path = vim.api.nvim_buf_get_name(bufnr)
            if path ~= "" and canonical_path(vim.fs.dirname(path)) == target_dir then
                paths[canonical_path(path)] = path
            end
        end
    end

    for path in pairs(paths) do
        local lines = lines_for_path(path)
        if not lines then
            return nil
        end
        if path:match("%.tf%.json$") then
            local ok, document = pcall(vim.json.decode, table.concat(lines, "\n"))
            if not ok or type(document) ~= "table" then
                return nil
            end
            local section = document[kind == "variable" and "variable" or "locals"]
            if type(section) == "table" and section[name] ~= nil then
                return true
            end
        else
            for _, declaration in ipairs(declarations_in(lines)) do
                if declaration.kind == kind and declaration.name == name then
                    return true
                end
            end
        end
    end
    return false
end

local function snapshots_unchanged(snapshots)
    for uri, original_lines in pairs(snapshots) do
        local current_lines = lines_for_uri(uri)
        if not current_lines or not vim.deep_equal(current_lines, original_lines) then
            return false
        end
    end
    return true
end

local function range_text(lines, range, encoding)
    if range.start.line ~= range["end"].line then
        return nil
    end
    local line = lines[range.start.line + 1]
    if not line then
        return nil
    end
    local start_col = vim.str_byteindex(line, encoding, range.start.character, true)
    local end_col = vim.str_byteindex(line, encoding, range["end"].character, true)
    return line:sub(start_col + 1, end_col)
end

local function range_for_name(declaration)
    return {
        start = { line = declaration.line, character = declaration.start_col },
        ["end"] = { line = declaration.line, character = declaration.start_col + #declaration.name },
    }
end

local function find_client(bufnr)
    for _, client in ipairs(vim.lsp.get_clients({ bufnr = bufnr, name = "terraformls" })) do
        if
            client:supports_method("textDocument/references", bufnr)
            and client:supports_method("textDocument/definition", bufnr)
        then
            return client
        end
    end
end

local function request(client, method, params, bufnr)
    local response = client:request_sync(method, params, 5000, bufnr)
    if not response or response.err or type(response.result) ~= "table" then
        return nil
    end
    return response.result
end

local function declaration_for_cursor(client, bufnr, params)
    local current_uri = vim.uri_from_bufnr(bufnr)
    local current_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local cursor_line = params.position.line
    local cursor_col = params.position.character
    local current_declaration = declaration_at(current_lines, cursor_line)
    if
        current_declaration
        and cursor_col >= current_declaration.start_col
        and cursor_col < current_declaration.start_col + #current_declaration.name
    then
        return current_uri, current_lines, current_declaration
    end

    local definitions = request(client, "textDocument/definition", params, bufnr)
    local target = definitions and definitions[1]
    if not target then
        return nil
    end
    local uri = target.targetUri or target.uri
    local selection = target.targetSelectionRange or target.range
    if not uri or not selection then
        return nil
    end
    local lines = lines_for_uri(uri)
    local declaration = lines and declaration_at(lines, selection.start.line)
    if not declaration or declaration.kind ~= "variable" and declaration.kind ~= "local" then
        return nil
    end
    return uri, lines, declaration
end

local function reference_range(lines, range, declaration, encoding)
    local text = range_text(lines, range, encoding)
    if text == declaration.name then
        return range
    end
    local prefix = declaration.kind == "variable" and "var." or "local."
    if text ~= prefix .. declaration.name then
        return nil
    end
    return {
        start = { line = range.start.line, character = range.start.character + #prefix },
        ["end"] = range["end"],
    }
end

function M.rename(bufnr)
    bufnr = bufnr or vim.api.nvim_get_current_buf()
    local client = find_client(bufnr)
    if not client then
        notify("terraform-ls with definition and reference support is not attached")
        return
    end

    local params = vim.lsp.util.make_position_params(0, client.offset_encoding)
    local uri, declaration_lines, declaration = declaration_for_cursor(client, bufnr, params)
    if not declaration then
        notify("PoC supports only input variable and local symbols; resource/module renames are not enabled")
        return
    end

    local references = request(client, "textDocument/references", {
        textDocument = { uri = uri },
        position = { line = declaration.line, character = declaration.start_col },
        context = { includeDeclaration = false },
    }, bufnr)
    if not references or #references == 0 then
        notify("terraform-ls returned no references; no edits were applied")
        return
    end

    local edits, seen, snapshots = {}, {}, { [uri] = vim.deepcopy(declaration_lines) }
    local function add_edit(edit_uri, range)
        local key = table.concat({ edit_uri, range.start.line, range.start.character }, ":")
        if not seen[key] then
            seen[key] = true
            edits[edit_uri] = edits[edit_uri] or {}
            edits[edit_uri][#edits[edit_uri] + 1] = { range = range, newText = "" }
        end
    end

    add_edit(uri, range_for_name(declaration))
    for _, location in ipairs(references) do
        if not location.uri or not location.range then
            notify("terraform-ls returned an unsupported reference location; no edits were applied")
            return
        end
        local reference_lines = lines_for_uri(location.uri)
        if not reference_lines then
            notify("A reference file could not be read; no edits were applied")
            return
        end
        if snapshots[location.uri] and not vim.deep_equal(snapshots[location.uri], reference_lines) then
            notify("Source changed while preparing rename; no edits were applied")
            return
        end
        snapshots[location.uri] = snapshots[location.uri] or vim.deepcopy(reference_lines)
        local range = reference_lines
            and reference_range(reference_lines, location.range, declaration, client.offset_encoding)
        if not range then
            notify("A reference was not a plain Terraform name; no edits were applied")
            return
        end
        add_edit(location.uri, range)
    end

    vim.ui.input(
        { prompt = "Rename Terraform " .. declaration.kind .. " '" .. declaration.name .. "' to: " },
        function(new_name)
            if not new_name then
                return
            end
            if not valid_identifier(new_name) then
                notify("Use a simple HCL identifier (letters, digits, '_' or '-')")
                return
            end
            if new_name == declaration.name then
                notify("The new name is unchanged", vim.log.levels.INFO)
                return
            end

            if not snapshots_unchanged(snapshots) then
                notify("Source changed before preview; no edits were applied")
                return
            end
            local collision = module_has_declaration(uri, declaration.kind, new_name)
            if collision == nil then
                notify("Could not inspect every Terraform file in the module; no edits were applied")
                return
            elseif collision then
                notify(
                    "A Terraform " .. declaration.kind .. " named '" .. new_name .. "' already exists in this module"
                )
                return
            end

            local changes = {}
            for edit_uri, uri_edits in pairs(edits) do
                for _, edit in ipairs(uri_edits) do
                    edit.newText = new_name
                end
                changes[edit_uri] = uri_edits
            end
            local file_count = vim.tbl_count(changes)
            local preview = {}
            for edit_uri, uri_edits in pairs(changes) do
                local edit_lines = lines_for_uri(edit_uri)
                local path = vim.fn.fnamemodify(vim.uri_to_fname(edit_uri), ":.")
                for _, edit in ipairs(uri_edits) do
                    local old_text = edit_lines and range_text(edit_lines, edit.range, client.offset_encoding) or "?"
                    preview[#preview + 1] =
                        string.format("%s:%d  %s → %s", path, edit.range.start.line + 1, old_text, new_name)
                end
            end
            table.sort(preview)
            notify("Proposed edits:\n" .. table.concat(preview, "\n"), vim.log.levels.INFO)
            local prompt = string.format(
                "Rename %s '%s' to '%s' at %d locations in %d files?",
                declaration.kind,
                declaration.name,
                new_name,
                vim.tbl_count(seen),
                file_count
            )
            vim.ui.select({ "Apply", "Cancel" }, { prompt = prompt }, function(choice)
                if choice ~= "Apply" then
                    return
                end
                if not snapshots_unchanged(snapshots) then
                    notify("Source changed after preview; no edits were applied")
                    return
                end
                collision = module_has_declaration(uri, declaration.kind, new_name)
                if collision == nil then
                    notify("Could not inspect every Terraform file in the module; no edits were applied")
                    return
                elseif collision then
                    notify(
                        "A Terraform "
                            .. declaration.kind
                            .. " named '"
                            .. new_name
                            .. "' already exists in this module"
                    )
                    return
                end
                vim.lsp.util.apply_workspace_edit({ changes = changes }, client.offset_encoding)
                notify(string.format("Renamed %s '%s'", declaration.kind, declaration.name), vim.log.levels.INFO)
            end)
        end
    )
end

return M
