local H = {}

function H.assert_eq(actual, expected, message)
    if vim.deep_equal(actual, expected) then
        return
    end
    error(string.format("%s\nexpected: %s\nactual: %s", message, vim.inspect(expected), vim.inspect(actual)))
end

function H.temp_root()
    local root = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(root, "p")
    return root
end

function H.write(path, lines)
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    vim.fn.writefile(lines, path)
    return path
end

function H.gradlew(root)
    vim.fn.writefile({}, root .. "/gradlew")
    vim.fn.setfperm(root .. "/gradlew", "rwxr-xr-x")
end

function H.gradle_runner()
    require("plugins.core.test")
    return assert(_G.__test_alternate._test.gradle, "missing JVM Gradle runner test surface")
end

-- 외부 서버 없이 LSP 계약을 검증하는 in-process 서버를 현재 버퍼에 붙인다.
-- handlers[method](params) 의 반환값이 응답이고, 받은 요청은 log 에 순서대로 남긴다.
function H.fake_lsp(name, capabilities, handlers, opts)
    local log = {}
    local client_id = vim.lsp.start(
        vim.tbl_extend("force", {
            name = name,
            root_dir = vim.uv.cwd(),
            cmd = function(dispatchers)
                local closing = false
                local function close()
                    if not closing then
                        closing = true
                        dispatchers.on_exit(0, 0)
                    end
                end
                return {
                    request = function(method, params, callback)
                        table.insert(log, { method = method, params = params })
                        if method == "initialize" then
                            callback(nil, { capabilities = capabilities })
                        elseif method == "shutdown" then
                            callback(nil, nil)
                        else
                            local handler = handlers[method]
                            callback(nil, handler and handler(params) or nil)
                        end
                        return true, #log
                    end,
                    notify = function(method)
                        if method == "exit" then
                            close()
                        end
                        return true
                    end,
                    is_closing = function()
                        return closing
                    end,
                    terminate = close,
                }
            end,
        }, opts or {}),
        {
            bufnr = 0,
            reuse_client = function()
                return false
            end,
        }
    )
    assert(client_id, "fake LSP did not start")
    vim.wait(1000, function()
        local client = vim.lsp.get_client_by_id(client_id)
        return client ~= nil and client.initialized == true
    end)
    return client_id, log
end

function H.stop_lsp(...)
    for _, client_id in ipairs({ ... }) do
        local client = vim.lsp.get_client_by_id(client_id)
        if client then
            client:stop(true)
        end
    end
    vim.wait(1000, function()
        return #vim.lsp.get_clients() == 0
    end)
end

-- vim.notify 와 vim.ui.select 를 가로채 UI 계약을 관찰한다.
-- choose(items, opts) 가 돌려준 항목을 선택하고 nil 이면 취소로 처리한다.
function H.capture_ui(choose)
    local ui = { notes = {}, selects = {} }
    local notify, select = vim.notify, vim.ui.select
    vim.notify = function(message, level)
        table.insert(ui.notes, { message = message, level = level })
    end
    vim.ui.select = function(items, opts, on_choice)
        table.insert(ui.selects, { items = items, opts = opts })
        local item, index
        if choose then
            item = choose(items, opts or {})
        end
        for i, candidate in ipairs(items) do
            if candidate == item then
                index = i
            end
        end
        on_choice(item, index)
    end
    function ui.restore()
        vim.notify, vim.ui.select = notify, select
    end
    return ui
end

return H
