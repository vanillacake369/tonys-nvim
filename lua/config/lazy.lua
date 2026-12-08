local lazypath = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
if not (vim.uv or vim.loop).fs_stat(lazypath) then
    local lazy_lock = {}
    local lockfile = vim.fn.stdpath("config") .. "/lazy-lock.json"
    if vim.fn.filereadable(lockfile) == 1 then
        local ok, decoded = pcall(vim.fn.json_decode, table.concat(vim.fn.readfile(lockfile), "\n"))
        lazy_lock = ok and decoded or {}
    end
    local lazy_pin = lazy_lock["lazy.nvim"] or {}

    vim.fn.system({
        "git",
        "clone",
        "--filter=blob:none",
        "https://github.com/folke/lazy.nvim.git",
        "--branch=" .. (lazy_pin.branch or "stable"),
        lazypath,
    })
    if vim.v.shell_error ~= 0 or not (vim.uv or vim.loop).fs_stat(lazypath) then
        error("failed to clone lazy.nvim")
    end
    if lazy_pin.commit then
        vim.fn.system({ "git", "-C", lazypath, "checkout", lazy_pin.commit })
        if vim.v.shell_error ~= 0 then
            error("failed to checkout lazy.nvim at " .. lazy_pin.commit)
        end
    end
end
vim.opt.rtp:prepend(lazypath)

-- lang 아래에는 lazy spec 과 language helper 가 함께 있다.
-- 명시한 spec 만 불러 helper 모듈이 plugin spec 으로 오인되지 않게 한다.
local language_modules = {
    "c_cpp",
    "docker",
    "go",
    "helm",
    "java",
    "java_mybatis",
    "javascript",
    "just",
    "lua",
    "markdown",
    "misc",
    "nix",
    "python",
    "rust",
    "shell",
    "terraform",
    "toml",
    "web",
    "xml",
    "yaml",
}

local language_specs = {}
for _, name in ipairs(language_modules) do
    local spec = require("plugins.lang." .. name)
    if type(spec[1]) == "table" then
        vim.list_extend(language_specs, spec)
    else
        table.insert(language_specs, spec)
    end
end

require("lazy").setup({
    spec = {
        { import = "plugins.core" },
        language_specs,
        { import = "plugins.navigation" },
        { import = "plugins.ui" },
        -- 전체 plugins tree 를 한 번에 import 해야 할 때만 임시로 켠다.
        -- { import = "plugins" },
    },
    checker = { enabled = true, notify = false },
    change_detection = {
        notify = false,
    },
    -- Nix 가 구성한 packpath/runtimepath 를 lazy.nvim 초기화 과정에서
    -- 지우지 않도록 성능 옵션을 바깥 scope 에서 한 번에 설명한다.
    performance = {
        reset_packpath = false,
        rtp = {
            reset = false,
        },
    },
    rocks = {
        hererocks = false,
    },
})
