local D=require("./common")
local Review=require("./review")
local Desktop=require("./desktop")
local Browser=require("./browser")
local Terminal=require("./terminal")

local function version(s)
    if s.version then return tostring(s.version):match("^[^\n%(]+") or "NOCA" end
    return if s.installed==false then "NOCA unavailable" else "Local device"
end
local function selector(m,narrow)
    local function options()
        local result={}
        for _,s in ipairs(m.state:get().sandboxes or {}) do
            table.insert(result,{
                label=if s.name and s.name~="" then s.name else s.id,value=s.id,icon="remote-server",
                description=if s.linked_vm and s.linked_vm~="" then "Linked to "..s.linked_vm else "No target linked",
            })
        end
        return result
    end
    return ui.column{
        grow=if narrow then 1 else nil,min_w=110,w=if narrow then nil else 218,
        D.Select{
            value=m.selection,options=options,name="Lite sandbox",placeholder="Select a Lite sandbox",w_full=true,
            disabled=function() return m.locked() or #(m.state:get().sandboxes or {})==0 end,
            size="sm",on_change=m.select,
        },
    }
end

local function setup(m,visible)
    local name=ui.use_state("")
    return D.stack(
        D.heading("tuning","Set up NOCA Lite",D.icon("close","Close setup",function() visible:set(false) end)),
        D.Settings.Group{
            D.Settings.Row{
                label="1. Check the operator",description="Install NOCA on this device. Make sure Docker and the NOCA gateway are running under your account.",
                stacked=true,control=D.code("noca version\nnoca gateway status"),
            },
            D.Settings.Row{
                label="2. Choose a Lite sandbox",description="Select an existing sandbox above or create one here. Creation requires approval.",
                stacked=true,control=D.stack(
                    D.Field{value=name,name="New sandbox name",placeholder="Sandbox name",size="sm",w_full=true},
                    D.row(D.action("Create sandbox","plus",function()
                        m.send("session","create",{sandbox=name:peek()})
                    end,function() return m.locked() or name:get()=="" or m.state:get().installed~=true end))
                )
            },
            D.Settings.Row{
                label="3. Link a registered target",description="Run this on the operator using your sandbox name and registered target ID. Refresh when linked.",
                stacked=true,control=D.code("noca sandbox link <sandbox> <target>"),
            },
        },
        D.row(D.action("Refresh sandboxes","refresh",function() visible:set(false) m.refresh() end,m.locked,"accent"))
    )
end
local function status(m)
    return ui.presence(function()
        local s=m.state:get()
        if s.pending then return "Review" end
        if s.ready then return "Connected" end
        if s.installed==false or s.error then return "Disconnected" end
        if s.installed==nil then return "Checking" end
        return if s.sandbox and s.sandbox~="" then "Unlinked" else "Setup"
    end,function(label)
        return D.Badge{
            label,dot=true,size="md",
            tone=if label=="Connected" then "success" elseif label=="Review" or label=="Disconnected" then "warning" else "neutral",
        }
    end)
end

local function session(m,narrow)
    local function details()
        local s=m.state:get()
        local v=s.session
        if not s.target or s.target=="" then return "No target linked" end
        if not v then return "No active session" end
        return (if v.status=="running" then "Running" else tostring(v.status or "Inactive")).."  ·  "..tostring(v.id or v.session_id or "")
    end
    local function controls()
        return ui.show(m.running,D.action("End session","stop",function() m.send("session","end") end,m.locked),
            D.action("Start session","action-play",function() m.send("session","start") end,function()
                return m.locked() or not m.state:get().ready
            end,"accent"))
    end
    return ui.column{
        w_full=true,gap="$space.3",rounded="$radius.xl",border=1,border_color="$zeron.settings.edge",bg="$zeron.settings.card",p="$space.3",
        ui.row{w_full=true,items="center",gap="$space.3",
            ui.row{w=34,h=34,shrink=0,rounded="$radius.lg",bg="$zeron.secondary.bg",color="$text.secondary",justify="center",items="center",D.Icon{name="laptop",size=19}},
            ui.column{grow=1,min_w=0,gap="$zeron.space.hair",
                D.Text{function()
                    local s=m.state:get()
                    return if s.target and s.target~="" then s.target else s.sandbox or "Sandbox"
                end,weight="$font.weight.medium",wrap=true},
                D.caption(details),
            },
            if narrow then nil else controls(),
        },
        D.capabilities(m),
        if narrow then D.row(controls()) else nil,
    }
end
local tabs={
    {value="desktop",label="Desktop",icon="monitor"},
    {value="browser",label="Browser",icon="global"},
    {value="terminal",label="Terminal",icon="terminal"},
    {value="activity",label="Activity",icon="clock-circle"},
}
local function controllers(m,tab,narrow,compact)
    local options={}
    for _,v in ipairs(tabs) do
        table.insert(options,{label=v.label,value=v.value,icon=if narrow then nil else v.icon})
    end
    return D.stack(
        D.Tabs{value=tab,options=options,size=if narrow then "sm" else "md",label="NOCA controllers"},
        ui.presence(function()
            local s=m.state:get()
            local t=tab:get()
            if t=="activity" then return t end
            if not m.running() then return "idle" end
            return t.."|"..tostring(s.sandbox).."|"..tostring(s.session.id).."|"..tostring(s.target)
        end,function(key)
            if key=="activity" then return Review.activity(m) end
            if key=="idle" then
                return D.Empty{icon="plug-circle",title="No active session",size="sm",
                    body="Start a Lite session to use the controllers."}
            end
            local view=tab:peek()
            local props={model=m,narrow=narrow}
            if view=="desktop" then return Desktop(props) elseif view=="browser" then return Browser(props) end
            return Terminal(props)
        end),
        if compact then ui.show(function() return tab:get()~="activity" end,Review.recent(m,nil,3)) else nil
    )
end

return ui.component(function(props)
    local m=props.model
    local narrow=ui.use_state(props.compact)
    local guide=ui.use_state(false)
    local tab=ui.use_state("desktop")
    local function selected()
        local s=m.state:get()
        return type(s.sandbox)=="string" and s.sandbox~=""
    end
    local function errorText()
        local s=m.state:get()
        return if m.problem:get()~="" then m.problem:get() else s.error or s.note or ""
    end
    local function toolbar(small)
        return ui.column{w_full=true,gap="$space.3",
            ui.row{
                w_full=true,gap="$space.2",items="center",
                D.Text{"NOCA Lite",style=if small then "heading" else "title"},
                status(m),
                ui.div{grow=1},
                if small then nil else selector(m,false),
                D.icon("refresh","Refresh NOCA",m.refresh,m.working),
                if props.open then D.icon("split-columns","Open session panel",props.open) else nil,
                D.icon("settings-minimalistic","NOCA Lite settings",props.settings),
            },
            if small then D.row(selector(m,true),D.icon("tuning","Setup guide",function() guide:toggle() end)) else nil,
        }
    end
    local function body(small)
        return ui.scroll{
            w_full=true,h_full=true,fade={8,12},fade_overflow=true,
            ui.column{w_full=true,items="center",px=if small then "$space.3" else "$space.5",
                pt=if small then "$space.3" else "$space.5",pb="$space.6",
                ui.column{
                    w_full=true,max_w=880,gap=if small then "$space.3" else "$space.4",selectable=true,
                    toolbar(small),
                    ui.show(function() return m.working() end,D.caption(function()
                        return if m.progress:get()~="" then m.progress:get() else "Waiting for NOCA…"
                    end)),
                    ui.show(function() return errorText()~="" end,D.Callout{title=errorText,tone="warning"}),
                    Review.approval(m),
                    ui.show(function() return guide:get() and not m.state:get().pending end,function() return setup(m,guide) end,
                        function()
                            return ui.show(selected, function()
                                return D.stack(
                                    session(m,small),
                                    ui.show(function() return not m.state:get().ready end,
                                        D.Callout{title="Check the target link",body="Confirm the sandbox and target are running, then refresh.",
                                            action={label="Setup guide",on_click=function() guide:set(true) end}}),
                                    controllers(m,tab,small,props.compact)
                                )
                            end,function()
                                return D.card(D.Empty{
                                    icon="remote-server",title="No Lite sandbox selected",
                                    body="Choose an existing Lite sandbox on this device to connect a target.",
                                    action={label="Setup guide",on_click=function() guide:set(true) end},
                                    size=if small then "sm" else "md",
                                })
                            end)
                        end),
                    ui.row{
                        w_full=true,gap="$space.2",items="center",
                        D.Text{function()
                            local s=m.state:get()
                            local last=if s.last_success then "  ·  Last success "..D.time(s.last_success) else ""
                            return version(s)..(if selected() then "  ·  Lite" else "")..last
                        end,style="caption",tone="secondary",grow=1,min_w=0,wrap=true},
                        if not small then D.action("Setup guide","tuning",function() guide:toggle() end,m.locked,"ghost") else nil,
                    },
                },
            },
        }
    end
    m.watch()
    return ui.column{
        w_full=true,h_full=true,id=if props.compact then "noca-session-panel" else "noca-page",
        on_resize=function(size)
            if size.w>0 then narrow:set(size.w<660 or props.compact) end
        end,
        ui.presence(function()
            local p=m.state:get().pending
            return (if narrow:get() then "compact" else "wide")..(if p then "-"..p.id else "")
        end,function() return body(narrow:peek()) end,{w_full=true,h_full=true}),
    }
end)
