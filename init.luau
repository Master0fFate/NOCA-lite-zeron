local zeron=require("./zeron")("noca-lite")
local PanelHome=require("@ds/panel_home")
local Dashboard=require("./ui/dashboard")
local model=require("./ui/model")(zeron,require("./ui/execute"))

local function settings()
    zeron.open({settings="plugin-noca-lite"})
end
local function open(panel)
    panel.open_tab{kind="noca-lite-session",title="NOCA Lite",icon="monitor",data={key="noca-lite"}}
end

zeron.page{
    id="noca-lite",title="NOCA Lite",icon="monitor",
    build=function()
        local panel=zeron.context("panel")
        return Dashboard{
            model=model,settings=settings,compact=false,
            open=if panel then function() open(panel) end else nil,
        }
    end,
}
zeron.tab("noca-lite-session",function()
    return Dashboard{model=model,settings=settings,compact=true}
end)
-- Use the same entry point as Zeron's built-in Git panel.
zeron.place{
    at="hook:panel.empty",
    after=function()
        local panel=zeron.context("panel")
        if not panel or not zeron.context("session") then return ui.div{} end
        return PanelHome.Row{id="noca-open",label="NOCA Lite",icon="monitor",on_click=function() open(panel) end}
    end,
}
