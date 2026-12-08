local H = require("tests.helpers")

-- 실행 파일이 없는 호스트에서는 서버를 등록하지 않아 시작 오류 알림이 생기지 않는다.
local executable = vim.fn.executable
local installed = {}
vim.fn.executable = function(name)
    return installed[name] and 1 or 0
end

local function servers(module)
    package.loaded[module] = nil
    local opts = {}
    for _, spec in ipairs(require(module)) do
        if spec[1] == "neovim/nvim-lspconfig" then
            spec.opts(nil, opts)
        end
    end
    return opts.servers or {}
end

H.assert_eq(servers("plugins.lang.markdown").marksman, nil, "Marksman must not be registered without its executable")
H.assert_eq(servers("plugins.lang.xml").lemminx, nil, "LemMinX must not be registered without its executable")

installed = { marksman = true, lemminx = true }
local marksman = servers("plugins.lang.markdown").marksman
local lemminx = servers("plugins.lang.xml").lemminx
vim.fn.executable = executable

H.assert_eq(marksman.cmd, { "marksman", "server" }, "Marksman command")
H.assert_eq(marksman.filetypes, { "markdown" }, "Marksman filetypes")
H.assert_eq(lemminx.cmd, { "lemminx" }, "LemMinX command")
H.assert_eq(lemminx.filetypes, { "xml", "xsd", "xsl", "xslt", "svg" }, "LemMinX filetypes")

-- 새 언어 spec 은 lazy.lua 의 명시 목록에 등록한다.
local lazy_source = table.concat(vim.fn.readfile("lua/config/lazy.lua"), "\n")
H.assert_eq(lazy_source:find('"xml",', 1, true) ~= nil, true, "xml language spec should be registered in lazy.lua")
