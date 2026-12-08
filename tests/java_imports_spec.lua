local H = require("tests.helpers")
local lsp = require("plugins.core.lsp")
local keymaps = require("config.keymaps")

-- GIVEN: 공통 LspAttach 설정과 jdtls 이름의 서버가 붙은 Java 버퍼.
lsp[3].config(nil, { servers = {} })

local root = H.temp_root()
local original_buf = vim.api.nvim_get_current_buf()
local function open(name, filetype)
    local path = H.write(root .. "/" .. name, { "import java.util.List;", "class A {}" })
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    vim.bo.filetype = filetype
    return vim.api.nvim_get_current_buf()
end

local function count(log, method, kind)
    local total = 0
    for _, request in ipairs(log) do
        local only = request.params and request.params.context and request.params.context.only
        if request.method == method and (not kind or (only and only[1] == kind)) then
            total = total + 1
        end
    end
    return total
end

local java_buf = open("A.java", "java")
local jdtls_id, jdtls_log = H.fake_lsp("jdtls", { codeActionProvider = true }, {
    ["textDocument/codeAction"] = function()
        return {}
    end,
})

-- WHEN: 저장을 두 번 한다.
vim.api.nvim_buf_set_lines(java_buf, 1, 2, false, { "class A { }" })
vim.cmd("silent write")
vim.api.nvim_buf_set_lines(java_buf, 1, 2, false, { "class A {}" })
vim.cmd("silent write")

-- THEN: 저장은 JDTLS import 정리를 요청하지 않는다.
H.assert_eq(count(jdtls_log, "java/organizeImports"), 0, "saving Java must not call java/organizeImports")
H.assert_eq(count(jdtls_log, "textDocument/codeAction"), 0, "saving Java must not request JDTLS save actions")

-- 명시적 import 정리는 Java 언어 spec 이 등록한 처리기를 한 번만 부른다.
local calls = {}
lsp.register_organize_imports_handler("java", function(bufnr)
    table.insert(calls, bufnr)
end)
lsp.organize_imports()
H.assert_eq(calls, { java_buf }, "explicit organize imports should call the Java handler once")
H.assert_eq(count(jdtls_log, "textDocument/codeAction"), 0, "the Java handler replaces the generic code action")
H.stop_lsp(jdtls_id)

-- 처리기가 없는 언어는 source.organizeImports 를 한 번 요청해 바로 적용한다.
local go_buf = open("a.go", "go")
local uri = vim.uri_from_bufnr(go_buf)
local go_id, go_log = H.fake_lsp("fake_go", { codeActionProvider = true }, {
    ["textDocument/codeAction"] = function(params)
        if params.context.only and params.context.only[1] == "source.organizeImports" then
            return {
                {
                    title = "Organize Imports",
                    kind = "source.organizeImports",
                    edit = {
                        changes = {
                            [uri] = {
                                {
                                    range = {
                                        start = { line = 0, character = 0 },
                                        ["end"] = { line = 1, character = 0 },
                                    },
                                    newText = "",
                                },
                            },
                        },
                    },
                },
            }
        end
        return {}
    end,
})
local ui = H.capture_ui(nil)
lsp.organize_imports()
vim.wait(500, function()
    return vim.api.nvim_buf_line_count(go_buf) == 1
end)
ui.restore()
H.assert_eq(vim.api.nvim_buf_get_lines(go_buf, 0, -1, false), { "class A {}" }, "generic organize imports should apply")
H.assert_eq(#ui.selects, 0, "a single organize imports action should apply without a list")
H.assert_eq(count(go_log, "textDocument/codeAction", "source.organizeImports"), 1, "organize imports is requested once")
H.stop_lsp(go_id)

-- 서버가 없으면 알리고 끝낸다.
ui = H.capture_ui(nil)
lsp.organize_imports()
ui.restore()
H.assert_eq(#ui.notes, 1, "organize imports without a provider should explain itself")

-- Java 언어 spec 은 pin 된 nvim-jdtls 의 organize_imports 에 연결한다.
local java_source = table.concat(vim.fn.readfile("lua/plugins/lang/java.lua"), "\n")
H.assert_eq(
    java_source:find('register_organize_imports_handler("java"', 1, true) ~= nil,
    true,
    "Java spec should register the organize imports handler"
)

local declared
for _, item in ipairs(keymaps.definitions.code) do
    if item[1] == "<leader>co" then
        declared = item.desc
    end
end
H.assert_eq(declared, "Organize Imports", "<leader>co should be declared")

vim.api.nvim_set_current_buf(original_buf)
vim.api.nvim_buf_delete(java_buf, { force = true })
vim.api.nvim_buf_delete(go_buf, { force = true })
vim.fn.delete(root, "rf")
