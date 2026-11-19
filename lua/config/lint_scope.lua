local M = {}
local generations = {}

function M.filter_diagnostics(diagnostics, ranges)
    local filtered = {}
    for _, diagnostic in ipairs(diagnostics or {}) do
        if require("config.change_ranges").contains(ranges, diagnostic.lnum or 0) then
            table.insert(filtered, diagnostic)
        end
    end
    return filtered
end

function M.should_run(policy, event, ranges)
    local external_lint = policy and policy.external_lint
    if type(external_lint) ~= "table" or external_lint.trigger ~= "write" then
        return true
    end
    return event == "BufWritePost" and type(ranges) == "table" and #ranges > 0
end

function M.invalidate(lint, names, bufnr)
    generations[bufnr] = (generations[bufnr] or 0) + 1
    for _, name in ipairs(names) do
        vim.diagnostic.reset(lint.get_namespace(name), bufnr)
    end
end

function M.capture(bufnr, ranges)
    generations[bufnr] = (generations[bufnr] or 0) + 1
    return {
        ranges = vim.deepcopy(ranges),
        changedtick = vim.api.nvim_buf_get_changedtick(bufnr),
        generation = generations[bufnr],
    }
end

local function filter_for_scope(diagnostics, bufnr, scope, namespace)
    if not vim.api.nvim_buf_is_valid(bufnr) then
        return {}
    end
    if
        scope
        and (generations[bufnr] ~= scope.generation or vim.api.nvim_buf_get_changedtick(bufnr) ~= scope.changedtick)
    then
        return namespace and vim.diagnostic.get(bufnr, { namespace = namespace }) or {}
    end
    if not scope or type(scope.ranges) ~= "table" then
        return diagnostics
    end
    return M.filter_diagnostics(diagnostics, scope.ranges)
end

local function parser_failure_diagnostic(bufnr, err, output)
    return {
        {
            bufnr = bufnr,
            lnum = 0,
            col = 0,
            message = ("Error while parsing linter output: %s\n%s"):format(tostring(err), output or ""),
            severity = vim.diagnostic.severity.ERROR,
        },
    }
end

function M.wrap_linter(linter, bufnr, scope, lint)
    local wrapped = linter
    local namespace = lint and lint.get_namespace(wrapped.name) or nil
    local parser = wrapped.parser
    if type(parser) == "function" then
        wrapped.parser = function(output, parser_bufnr, cwd)
            parser_bufnr = parser_bufnr or bufnr
            local ok, diagnostics = pcall(parser, output, parser_bufnr, cwd)
            if not ok then
                diagnostics = parser_failure_diagnostic(parser_bufnr, diagnostics, output)
            end
            return filter_for_scope(diagnostics, parser_bufnr, scope, namespace)
        end
    elseif type(parser) == "table" and type(parser.on_done) == "function" then
        local original_on_done = parser.on_done
        parser.on_done = function(publish, parser_bufnr, cwd)
            original_on_done(function(diagnostics)
                vim.schedule(function()
                    if not vim.api.nvim_buf_is_valid(parser_bufnr) then
                        publish({}, parser_bufnr)
                        return
                    end
                    publish(filter_for_scope(diagnostics, parser_bufnr, scope, namespace), parser_bufnr)
                end)
            end, parser_bufnr, cwd)
        end
    end
    return wrapped
end

return M
