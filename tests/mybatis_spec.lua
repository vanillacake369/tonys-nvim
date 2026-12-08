local H = require("tests.helpers")
local mybatis_spec = require("plugins.lang.java_mybatis")

local root = H.temp_root()
local xml = H.write(root .. "/src/main/resources/static/mybatis/livemarket/livemarketDao.xml", {
    '<mapper namespace="io.vpplab.client.domain.livemarket.LiveMarketDao">',
    '  <select id="getParticipatePortfolios">SELECT 1</select>',
    "</mapper>",
})
H.write(root .. "/build/main/static/mybatis/livemarket/livemarketDao.xml", { "generated copy" })
H.write(root .. "/.git/objects/static/mybatis/livemarket/livemarketDao.xml", { "git copy" })

local fs = {
    find_files_by_name = function()
        return {}
    end,
}
local original_fs = package.loaded["mybatis.util.fs"]
local original_mybatis = package.loaded.mybatis
local original_lsp = package.loaded["plugins.core.lsp"]
local is_mapper = false
local jumps = 0
local handlers = {}
package.loaded["mybatis.util.fs"] = fs
package.loaded.mybatis = {
    setup = function() end,
    is_mapper_file = function()
        return is_mapper
    end,
    jump_or_fallback = function()
        jumps = jumps + 1
    end,
}
package.loaded["plugins.core.lsp"] = {
    register_definition_handler = function(filetype, handler)
        handlers[filetype] = handler
    end,
    smart_definition = function() end,
}

mybatis_spec.config(nil, mybatis_spec.opts)
local matches = fs.find_files_by_name(root, "LiveMarketDao.xml", {
    exclude_dirnames = { ".git", "build" },
})

H.assert_eq(matches, { xml }, "MyBatis XML lookup should tolerate repository filename casing")

-- 공통 LSP 는 등록된 처리기의 반환값으로 MyBatis 점프와 Java LSP 경로를 나눈다.
-- true 는 XML 점프를 실행했다는 뜻이고 false 는 LSP definition 으로 넘긴다는 뜻이다.
local signature =
    "    List<LiveMarketDto.PortfolioInfoResponse> getParticipatePortfolios(LiveMarketDto.PortfolioInfoRequest dto);"
local original_buf = vim.api.nvim_get_current_buf()
local java_buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(java_buf, 0, -1, false, { signature })
vim.api.nvim_set_current_buf(java_buf)
vim.bo[java_buf].filetype = "java"

local function route(word, mapper)
    is_mapper = mapper
    jumps = 0
    vim.api.nvim_win_set_cursor(0, { 1, signature:find(word, 1, true) - 1 })
    return { handled = handlers.java(java_buf), jumps = jumps }
end

H.assert_eq(type(handlers.java), "function", "MyBatis should register a Java definition handler")
H.assert_eq(type(handlers.xml), "function", "MyBatis should register an XML definition handler")
H.assert_eq(route("LiveMarketDto", true), { handled = false, jumps = 0 }, "DTO type should use the Java LSP definition")
H.assert_eq(
    route("PortfolioInfoResponse", true),
    { handled = false, jumps = 0 },
    "nested response type should use the Java LSP definition"
)
H.assert_eq(
    route("getParticipatePortfolios", true),
    { handled = true, jumps = 1 },
    "mapper method name should use the MyBatis XML jump"
)
H.assert_eq(
    route("getParticipatePortfolios", false),
    { handled = false, jumps = 0 },
    "non-mapper Java should use the Java LSP definition"
)

local xml_buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_set_current_buf(xml_buf)
vim.bo[xml_buf].filetype = "xml"
is_mapper, jumps = true, 0
H.assert_eq(handlers.xml(xml_buf), true, "mapper XML should use the MyBatis jump")
H.assert_eq(jumps, 1, "mapper XML should jump once")
is_mapper, jumps = false, 0
H.assert_eq(handlers.xml(xml_buf), false, "plain XML should use the XML LSP definition")
H.assert_eq(jumps, 0, "plain XML must not call the MyBatis jump")

-- 이 spec 이 등록한 FileType 훅이 mybatis 가 없는 뒤 spec 의 Java 버퍼에서 실행되지 않게 한다.
vim.api.nvim_del_augroup_by_name("MybatisDefinition")
package.loaded["mybatis.util.fs"] = original_fs
package.loaded.mybatis = original_mybatis
package.loaded["plugins.core.lsp"] = original_lsp
vim.api.nvim_set_current_buf(original_buf)
vim.api.nvim_buf_delete(java_buf, { force = true })
vim.api.nvim_buf_delete(xml_buf, { force = true })
