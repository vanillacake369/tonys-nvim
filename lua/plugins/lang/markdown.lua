return {
    -- Markdown LSP(Marksman)는 실행 파일이 있는 호스트에서만 등록한다.
    -- 문서 간 링크의 정의 이동, 참조, 깨진 링크 진단을 담당한다.
    {
        "neovim/nvim-lspconfig",
        opts = function(_, opts)
            if vim.fn.executable("marksman") ~= 1 then
                return
            end
            opts.servers = opts.servers or {}
            opts.servers.marksman = {
                cmd = { "marksman", "server" },
                filetypes = { "markdown" },
            }
        end,
    },
    -- Markdown block/inline parser 를 treesitter 공통 설치 목록에 추가한다.
    {
        "nvim-treesitter/nvim-treesitter",
        opts = function(_, opts)
            opts.ensure_installed = opts.ensure_installed or {}
            vim.list_extend(opts.ensure_installed, { "markdown", "markdown_inline" })
        end,
    },
    -- Markdown prose formatting 은 prettier 로 conform 에 연결한다.
    {
        "stevearc/conform.nvim",
        opts = function(_, opts)
            opts.formatters_by_ft = opts.formatters_by_ft or {}
            opts.formatters_by_ft.markdown = { "prettier" }
        end,
    },
}
