return {
    -- HTML/CSS/JSON LSP 서버를 공통 lspconfig 서버 목록에 등록한다.
    -- 웹 기본 filetype 들을 VSCode language server 묶음으로 처리한다.
    {
        "neovim/nvim-lspconfig",
        opts = function(_, opts)
            opts.servers = opts.servers or {}
            opts.servers.html = {
                cmd = { "vscode-html-language-server", "--stdio" },
                filetypes = { "html", "templ" },
            }
            opts.servers.cssls = {
                cmd = { "vscode-css-language-server", "--stdio" },
                filetypes = { "css", "scss", "less" },
            }
            opts.servers.jsonls = {
                cmd = { "vscode-json-language-server", "--stdio" },
                filetypes = { "json", "jsonc" },
                -- YAML 과 같은 로컬 SchemaStore 카탈로그로 파일과 스키마를 연결한다.
                -- 스키마 본문은 서버가 필요할 때 원격에서 받는다.
                settings = {
                    json = {
                        schemas = require("schemastore").json.schemas(),
                        validate = { enable = true },
                    },
                },
            }
        end,
    },
    -- HTML/CSS/JSON parser 를 treesitter 공통 설치 목록에 추가한다.
    {
        "nvim-treesitter/nvim-treesitter",
        opts = function(_, opts)
            opts.ensure_installed = opts.ensure_installed or {}
            vim.list_extend(opts.ensure_installed, { "html", "css", "json", "json5" })
        end,
    },
    -- 웹 파일 formatter 는 prettier 로 conform 에 연결한다.
    {
        "stevearc/conform.nvim",
        opts = function(_, opts)
            opts.formatters_by_ft = opts.formatters_by_ft or {}
            opts.formatters_by_ft.html = { "prettier" }
            opts.formatters_by_ft.templ = { "prettier" }
            opts.formatters_by_ft.css = { "prettier" }
            opts.formatters_by_ft.scss = { "prettier" }
            opts.formatters_by_ft.less = { "prettier" }
            opts.formatters_by_ft.json = { "prettier" }
            opts.formatters_by_ft.jsonc = { "prettier" }
        end,
    },
}
