return {
    -- XML LSP(LemMinX)는 실행 파일이 있는 호스트에서만 등록한다. XSD 진단·완성과
    -- 일반 XML 의 gd 를 담당하고, MyBatis mapper 의 gd 는 java_mybatis 처리기가 먼저 받는다.
    {
        "neovim/nvim-lspconfig",
        opts = function(_, opts)
            if vim.fn.executable("lemminx") ~= 1 then
                return
            end
            opts.servers = opts.servers or {}
            opts.servers.lemminx = {
                cmd = { "lemminx" },
                filetypes = { "xml", "xsd", "xsl", "xslt", "svg" },
            }
        end,
    },
    -- XML parser 를 treesitter 공통 설치 목록에 추가한다.
    {
        "nvim-treesitter/nvim-treesitter",
        opts = function(_, opts)
            opts.ensure_installed = opts.ensure_installed or {}
            vim.list_extend(opts.ensure_installed, { "xml" })
        end,
    },
}
