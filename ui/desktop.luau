local D=require("./common")
local coordinates=require("./coordinates")

local operations={
    {value="click",label="Click"}, {value="move",label="Move pointer"}, {value="scroll",label="Scroll"},
    {value="type",label="Type text"}, {value="key",label="Press key"}, {value="hotkey",label="Shortcut"},
}

return ui.component(function(props)
    local m=props.model
    local expanded=ui.use_state(false)
    local width=ui.use_state(0)
    local action=ui.use_state("click")
    local button=ui.use_state("left")
    local direction=ui.use_state("down")
    local amount=ui.use_state("3")
    local x=ui.use_state("")
    local y=ui.use_state("")
    local words=ui.use_state("")
    local selected=ui.use_state("")
    local frame=ui.ref()
    local fullFrame=ui.ref()
    local function pointer()
        local a=action:get()
        return a=="click" or a=="move" or a=="scroll"
    end
    local function observation()
        local o=m.state:get().observation
        return if o and o.state_id==m.decoded:get() then o else nil
    end
    local expired=D.expired(observation)
    local function activate()
        local o=observation()
        if not o or m.locked() or expired() then return end
        local a=action:peek()
        local args={state_id=o.state_id}
        if pointer() then
            if selected:peek()~=o.state_id then m.problem:set("Choose coordinates on this capture first.") return end
            args.x,args.y=tonumber(x:peek()),tonumber(y:peek())
            if a=="click" then args.button=button:peek()
            elseif a=="scroll" then args.direction=direction:peek() args.amount=tonumber(amount:peek()) end
        elseif a=="hotkey" then
            args.keys={}
            for k in words:peek():gmatch("[^+%s]+") do table.insert(args.keys,k) end
        elseif a=="type" then args.text=words:peek()
        else args.key=words:peek() end
        m.send("computer",a,args)
        words:set("")
    end
    local function pick(e,box)
        local o=observation()
        if not o or m.locked() or not pointer() or expired() then return end
        local px,py=coordinates(o.width,o.height,box.width or 0,box.height or 0,e.local_x,e.local_y)
        if not px then return end
        selected:set(o.state_id)
        x:set(tostring(px)) y:set(tostring(py))
        expanded:set(false)
    end
    local function cursor()
        return if pointer() and not expired() and not m.locked() then "crosshair" else "default"
    end
    local function preview()
        local fallback={width=1180,height=800}
        local function size()
            local ok,value=pcall(function() return ui.shared("zgx.window.size",fallback):get() end)
            return if ok and type(value)=="table" then value else fallback
        end
        return ui.modal{
            open=expanded,label="Desktop capture",p="$space.4",rounded="$radius.xl",
            w=function() return math.max(240,(size().width or 1180)-60) end,
            h=function() return math.max(180,(size().height or 800)-70) end,
            build=function()
                return ui.column{w_full=true,h_full=true,gap="$space.3",
                    D.heading("monitor",function()
                        if expired() then return "Desktop · Capture again to interact" end
                        return if pointer() then "Desktop · Pick a point to set coordinates" else "Desktop capture"
                    end,D.icon("close","Close preview",function() expanded:set(false) end)),
                    ui.div{
                        ref=fullFrame,w_full=true,grow=1,min_h=0,h=0,cursor=cursor,
                        on_press=function(e) pick(e,fullFrame) end,
                        ui.image{src=m.picture,w_full=true,h_full=true,fit="contain"},
                    },
                }
            end,
        }
    end
    local function pictureSize()
        local o=observation()
        if not o then return 160 end
        return math.clamp((width:get()>0 and width:get() or 460)*o.height/o.width,120,if props.narrow then 240 else 386)
    end
    local function disableAction()
        if expired() or m.locked() or not m.has("computer",action:get()) or not m.running() then return true end
        local o=observation()
        if not o then return true end
        if pointer() then return not tonumber(x:get()) or not tonumber(y:get()) or selected:get()~=o.state_id end
        return words:get()==""
    end
    local function field(value,name)
        return ui.column{grow=1,w=68,min_w=58,D.Field{value=value,name=name,placeholder=name,inputmode="numeric",size="sm",w_full=true}}
    end
    -- Coordinates entered manually are bound to the same observation as a pointer selection.
    ui.effect(function()
        local id=m.decoded:get()
        x:set("") y:set("") selected:set(id) expanded:set(false)
    end)
    return D.card(
        D.heading("monitor","Desktop",D.action("Capture","gallery",m.capture,D.when(m,"computer","capture"),"accent")),
        ui.show(function() return not m.has("computer","capture") end,D.caption("This target does not report screenshot support.")),
        ui.show(function() return observation()~=nil end,function()
            return D.stack(
                ui.div{
                    ref=frame,w_full=true,h=pictureSize,rounded="$radius.md",overflow="hidden",
                    on_resize=function(size) width:set(size.w) end,
                    cursor=cursor,on_press=function(e) pick(e,frame) end,
                    ui.image{src=m.picture,w_full=true,h_full=true,fit="contain"},
                },
                ui.row{w_full=true,gap="$space.2",items="center",
                    D.Text{function()
                        local o=observation()
                        return if o then tostring(o.width).." × "..tostring(o.height).." · "..D.time(o.at) else ""
                    end,style="caption",tone="secondary",grow=1,min_w=0},
                    D.icon("expand-arrows","Expand preview",function() expanded:set(true) end),
                    preview(),
                },
                D.meta("Observation",function() local o=observation() return if o then o.state_id else "" end,true),
                ui.show(expired,D.caption("This capture expired. Capture the desktop again to interact.","primary")),
                D.Select{value=action,name="Desktop action",w_full=true,size="sm",options=function()
                    local list={}
                    for _,v in ipairs(operations) do
                        table.insert(list,{label=v.label,value=v.value,disabled=not m.has("computer",v.value)})
                    end
                    return list
                end,on_change=function() words:set("") end},
                ui.show(pointer,function()
                    return ui.column{w_full=true,gap="$space.2",
                        D.caption("Pick a point on the image or enter its pixel coordinates."),
                        D.row(field(x,"X"),field(y,"Y"),ui.show(function() return action:get()=="click" end,
                            D.Select{value=button,options=D.options({"left","middle","right"}),name="Mouse button",w=92,size="sm"})),
                        ui.show(function() return action:get()=="scroll" end,D.row(
                            D.Select{value=direction,options=D.options({"up","down","left","right"}),name="Direction",size="sm",w=110},
                            field(amount,"Amount"))),
                    }
                end,function()
                    return D.Field{value=words,name="Text, key or shortcut",size="sm",w_full=true,placeholder=function()
                        return if action:get()=="type" then "Text for focused window" elseif action:get()=="key" then "Key, e.g. enter" else "Keys, e.g. ctrl+s"
                    end}
                end),
                D.row(D.action("Review action","shield-check",activate,disableAction))
            )
        end,function()
            return ui.column{w_full=true,bg="$zeron.secondary.bg",rounded="$radius.lg",py="$space.4",px="$space.2",
                D.Empty{icon="gallery",size="sm",title=function()
                    return if m.state:get().observation then "Loading capture…" else "No desktop capture"
                end,body="Capture the desktop to inspect the screen and choose an action."}
            }
        end)
    )
end)
