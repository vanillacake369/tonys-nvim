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
package.loaded["mybatis.util.fs"] = fs
package.loaded.mybatis = {
    setup = function() end,
    is_mapper_file = function()
        return false
    end,
}
package.loaded["plugins.core.lsp"] = {
    register_definition_handler = function() end,
    smart_definition = function() end,
}

mybatis_spec.config(nil, mybatis_spec.opts)
local matches = fs.find_files_by_name(root, "LiveMarketDao.xml", {
    exclude_dirnames = { ".git", "build" },
})
package.loaded["mybatis.util.fs"] = original_fs
package.loaded.mybatis = original_mybatis
package.loaded["plugins.core.lsp"] = original_lsp

H.assert_eq(matches, { xml }, "MyBatis XML lookup should tolerate repository filename casing")

local signature =
    "    List<LiveMarketDto.PortfolioInfoResponse> getParticipatePortfolios(LiveMarketDto.PortfolioInfoRequest dto);"
H.assert_eq(
    require("plugins.core.lsp").is_java_mapper_method_name(signature, signature:find("LiveMarketDto", 1, true) - 1),
    false,
    "DTO type should use the Java LSP definition"
)
H.assert_eq(
    require("plugins.core.lsp").is_java_mapper_method_name(
        signature,
        signature:find("PortfolioInfoResponse", 1, true) - 1
    ),
    false,
    "nested response type should use the Java LSP definition"
)
H.assert_eq(
    require("plugins.core.lsp").is_java_mapper_method_name(
        signature,
        signature:find("getParticipatePortfolios", 1, true) - 1
    ),
    true,
    "mapper method name should use the MyBatis XML jump"
)
