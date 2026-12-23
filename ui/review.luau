local D=require("./common")
local M={}
local controllers={computer="Desktop",browser="Browser",terminal="Terminal",session="Session"}
local icons={computer="monitor",browser="global",terminal="terminal",session="remote-server"}
local labels={
    pending="Waiting for approval",running="Running",completed="Completed",failed="Failed",
    denied="Denied",expired="Expired",outcome_unknown="Outcome unknown",unknown="Outcome unknown",
}
local tones={
    pending="warning",running="accent",completed="success",failed="danger",
    denied="neutral",expired="neutral",outcome_unknown="warning",unknown="warning",
}
local effects={
    start="Start a Lite session on this sandbox.", create="Create a Lite sandbox. Link a target separately in NOCA.",
    ["end"]="Interrupt the current Lite session. Its request history stays in NOCA.",
    execute="Run the command on the target and wait for its result.",
    execute_async="Start a background command on the target.",
    write="Create or overwrite this file on the target.",
    cancel="Ask the target to stop this terminal operation.",
    initiate="Open a browser session on the target.", cleanup="Close the browser session on the target.",
    navigate="Load this destination in the current tab.", refresh="Reload the current page.",
    back="Move back in this tab’s browsing history.", open_tab="Open a new tab on the target.",
    switch_tab="Focus the selected browser tab.", close_tab="Close the selected browser tab.",
    input="Enter text in the indexed element.", type="Type into the focused application.",
    key="Press this key in the focused application.", hotkey="Send this shortcut to the focused application.",
    click="Click the specified location or page element.", move="Move the pointer on the target.",
    scroll="Scroll at the specified location.",
}
local function human(action)
    local s=tostring(action or "action"):gsub("_"," ")
    return (s:gsub("^%l",string.upper))
end

function M.approval(m)
    -- Bind the buttons to this exact displayed record, never to a future snapshot.
    return ui.presence(function()
        local p=m.state:get().pending
        return p and p.id or nil
    end,function(id)
        local p=m.state:peek().pending
        if not p or p.id~=id then return ui.div{} end
        local args=p.args or {}
        local expired=ui.use_state(p.expires~=nil and p.expires<=os.time())
        if p.expires then
            ui.after(math.max(0,p.expires-os.time()+1)*1000,function()
                expired:set(true)
                m.sync()
            end)
        end
        local fields={}
        local function add(label,value)
            if value~=nil then table.insert(fields,D.meta(label,tostring(value),true)) end
        end
        add("Sandbox",p.sandbox)
        add("Target",p.target)
        add("Lite session",p.session_id)
        add("Requested by",p.origin)
        if p.action=="execute" or p.action=="execute_async" then
            local seconds=if p.action=="execute_async" then 300 else math.max(1,p.timeout-2)
            add("Time limit",tostring(seconds).." s on target")
        end
        local ordered={"new_session_id","browser_session_id","state_id","operation_id","url","target_id","index","x","y","button","direction","amount","key","keys","path","command","text","content"}
        local names={new_session_id="New session",browser_session_id="Browser ID",state_id="Observation",operation_id="Operation",url="Destination",target_id="Tab ID",index="Element"}
        local shown={sandbox=true,session_id=true,controller=true,action=true}
        for _,k in ipairs(ordered) do
            local value=args[k]
            if value~=nil then
                if k=="command" or k=="content" or k=="text" then
                    table.insert(fields,D.caption(human(k)))
                    table.insert(fields,D.code(if value=="" then "(empty)" else value))
                else
                    add(names[k] or human(k),if type(value)=="table" then ui.json.encode(value) else value)
                end
            end
            shown[k]=true
        end
        for k,v in pairs(args) do
            if not shown[k] then add(human(k),ui.json.encode(v)) end
        end
        return ui.column{
            id="noca-review",w_full=true,p="$space.4",gap="$space.3",rounded="$radius.xl",
            border=1,border_color="$zeron.tone.warning.edge",bg="$zeron.tone.warning.wash",
            D.row(D.Badge{"Waiting for approval",icon="shield-check",tone="warning",size="md"},
                D.Text{"Expires "..D.time(p.expires),style="caption",tone="secondary"}),
            D.heading(icons[p.controller] or "shield-check",(controllers[p.controller] or "NOCA").." · "..human(p.action)),
            D.caption(effects[p.action] or "This action can change the target."),
            ui.column{w_full=true,gap="$space.1",table.unpack(fields)},
            D.row(
                D.action("Deny","close",function() m.decide(p,false) end,m.working),
                D.action("Approve once","check",function() m.decide(p,true) end,function()
                    return expired:get() or m.working()
                end,"accent")
            ),
        }
    end)
end

local function entry(item)
    local status=item.status or "unknown"
    local title=controllers[item.controller] or tostring(item.controller or "NOCA")
    local duration=if item.duration_ms then "  ·  "..tostring(item.duration_ms).." ms" else ""
    local time=if item.started_at then tostring(item.started_at):gsub("T"," "):gsub("%.%d+",""):gsub("Z$"," UTC") else D.time(item.at)
    local action=if item.started_at then item.action else human(item.action)
    return ui.column{
        w_full=true,py="$space.2",gap="$space.1",
        ui.row{w_full=true,items="center",gap="$space.2",color="$text.secondary",
            D.Icon{name=icons[item.controller] or "clock-circle",size=15},
            D.Text{title.." · "..action,style="caption",grow=1,min_w=0,wrap=true},
            D.Badge{labels[status] or human(status),tone=tones[status] or "neutral",size="sm"},
        },
        D.caption(time..duration,"tertiary"),
        if item.error and item.error~="" and status~="denied" then D.caption(tostring(item.error),"danger") else nil,
    }
end

function M.recent(m,controller,limit)
    local rows=ui.computed(function()
        local list={}
        for _,r in ipairs(m.state:get().history or {}) do
            if not controller or r.controller==controller then
                table.insert(list,r)
                if #list>=limit then break end
            end
        end
        return list
    end)
    return ui.show(function() return #rows:get()>0 end,ui.column{
        w_full=true,gap="$space.1",
        D.heading("clock-circle",if controller then "Recent browser actions" else "Recent activity"),
        ui.each(rows,entry,{w_full=true}),
    })
end

function M.activity(m)
    local requests=ui.computed(function()
        local list={}
        local source=m.state:get().requests or {}
        for i=#source,1,-1 do
            local r=source[i]
            local code=r.status_code
            local failed=r.failed or r.error or (code and (code<200 or code>=300))
            table.insert(list,{
                controller=r.service,action=tostring(r.method or "").." "..tostring(r.path or "")..(if code then " · "..code else ""),
                status=if failed then "failed" elseif code then "completed" else "outcome_unknown",
                started_at=r.started_at,duration_ms=r.duration_ms,
                error=if type(r.error)=="string" then r.error else nil,
            })
        end
        return list
    end)
    return D.card(
        M.recent(m,nil,200),
        ui.show(function() return #requests:get()>0 end,ui.column{
            w_full=true,pt="$space.2", D.heading("list","NOCA request log"),
            ui.each(requests,entry,{w_full=true}),
        }),
        ui.show(function() return #requests:get()==0 and #(m.state:get().history or {})==0 end,
            D.Empty{icon="clock-circle",title="No activity yet",body="Requests and approval decisions will appear here.",size="sm"})
    )
end
return M
