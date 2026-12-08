local H = require("tests.helpers")
local lsp = require("plugins.core.lsp")

-- GIVEN: 서로 다른 root 와 기능을 가진 두 서버가 붙은 버퍼.
local original_buf = vim.api.nvim_get_current_buf()
local root = H.temp_root()
vim.cmd("edit " .. vim.fn.fnameescape(H.write(root .. "/a.txt", { "x" })))
local bufnr = vim.api.nvim_get_current_buf()
local first = H.fake_lsp("zeta", { codeActionProvider = true, callHierarchyProvider = true }, {}, {
    root_dir = root .. "/one",
})
local second = H.fake_lsp("alpha", {}, {}, { root_dir = root .. "/two" })

-- WHEN
local lines = lsp.inspect_lines(bufnr)

-- THEN: client 별 root 와 지원 기능을 읽을 수 있다.
local text = table.concat(lines, "\n")
H.assert_eq(text:find("alpha", 1, true) ~= nil and text:find("zeta", 1, true) ~= nil, true, "every client is listed")
H.assert_eq(lines[1]:find("zeta", 1, true) ~= nil, true, "the client that supports the most comes first")
H.assert_eq(text:find(root .. "/one", 1, true) ~= nil, true, "the client's root is shown")
H.assert_eq(text:find(root .. "/two", 1, true) ~= nil, true, "the second client's root is shown")
local function line_with(needle)
    for _, line in ipairs(lines) do
        if line:find(needle, 1, true) then
            return line
        end
    end
end
H.assert_eq(
    line_with("Code Action"),
    "  yes  Code Action / Refactor (gra, <leader>cr)",
    "supported method with its key"
)
H.assert_eq(line_with("Type Hierarchy"), "  no   Type Hierarchy (grh)", "unsupported method")
H.stop_lsp(first, second)

-- 서버가 없으면 그 사실과 파일타입을 알려 준다.
vim.bo[bufnr].filetype = "text"
H.assert_eq(
    lsp.inspect_lines(bufnr),
    { "No LSP client attached to this buffer (filetype: text)." },
    "no client message"
)

local declared
for _, item in ipairs(require("config.keymaps").definitions.code) do
    if item[1] == "<leader>ci" then
        declared = item.desc
    end
end
H.assert_eq(declared, "Inspect LSP (clients, root, methods)", "<leader>ci should be declared")

-- Go 디버그는 파일 하나가 아니라 현재 패키지 디렉터리를 대상으로 한다.
local dap = { adapters = {}, configurations = {} }
for _, spec in ipairs(require("plugins.lang.go")) do
    if spec[1] == "mfussenegger/nvim-dap" then
        local opts = {}
        spec.opts(nil, opts)
        opts.setup[1](dap)
    end
end
for _, config in ipairs(dap.configurations.go) do
    H.assert_eq(config.program, "${fileDirname}", config.name .. " should debug the package of the current file")
end
H.assert_eq(dap.configurations.go[2].mode, "test", "test configuration keeps test mode")

-- dlv 는 자기 cwd 에서 빌드한다. Neovim 의 cwd 가 다른 프로젝트여도 대상 패키지에서 띄운다.
local resolved
dap.adapters.delve(function(adapter)
    resolved = adapter
end, { program = root })
H.assert_eq(resolved.executable.cwd, root, "Delve should start in the package directory")
H.assert_eq(resolved.executable.command, "dlv", "Delve command")
dap.adapters.delve(function(adapter)
    resolved = adapter
end, { program = root .. "/a.txt" })
H.assert_eq(resolved.executable.cwd, root, "a file program resolves to its directory")

vim.api.nvim_set_current_buf(original_buf)
vim.api.nvim_buf_delete(bufnr, { force = true })
vim.fn.delete(root, "rf")
