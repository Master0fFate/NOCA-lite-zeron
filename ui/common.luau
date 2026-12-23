local D = {
    Text=require("@ds/text"), Button=require("@ds/button"), Icon=require("@ds/icon"),
    IconButton=require("@ds/icon_button").IconButton, Badge=require("@ds/badge").Badge,
    Field=require("@ds/text_field"), Area=require("@ds/text_area"), Select=require("@ds/select"),
    Empty=require("@ds/empty_state"), Callout=require("@ds/banner").Callout,
    Settings=require("@ds/settings"), Tabs=require("@ds/tabs"),
}

function D.time(value)
    if type(value) == "number" then return os.date("%H:%M:%S",value) end
    return type(value) == "string" and (value:match("T(%d+:%d+:%d+)") or value) or "—"
end
-- One local timer per displayed observation, owned by the active view. There
-- is no periodic work and the service revalidates the deadline on approval.
function D.expired(source)
    local stale=ui.use_state(false)
    local deadline,stop
    ui.effect(function()
        local item=source()
        local nextDeadline=item and item.expires
        if deadline==nextDeadline then return end
        if stop then stop() stop=nil end
        deadline=nextDeadline
        local seconds=if deadline then deadline-os.time() else 0
        stale:set(deadline~=nil and seconds<=0)
        if seconds>0 then
            stop=ui.after(seconds*1000,function() stale:set(true) end)
        end
    end)
    return function() return stale:get() end
end
function D.caption(value,tone)
    return D.Text{value,style="caption",tone=tone or "secondary",wrap=true,w_full=true}
end
function D.code(value)
    return ui.column{
        w_full=true, p="$space.3", gap="$space.1", bg="$zeron.secondary.bg", rounded="$radius.md", selectable=true,
        D.Text{value,style="mono",wrap=true,w_full=true},
    }
end
function D.row(...)
    return ui.row{w_full=true,items="center",gap="$space.2",flex_wrap=true,...}
end
function D.stack(...)
    return ui.column{w_full=true,gap="$space.3",...}
end
function D.card(...)
    return ui.column{
        w_full=true,p="$space.4",gap="$space.3",rounded="$radius.xl",
        bg="$zeron.settings.card",border=1,border_color="$zeron.settings.edge",...
    }
end
function D.meta(label,value,mono)
    return ui.row{
        w_full=true,items="start",gap="$space.2",
        D.Text{label,style="caption",tone="secondary",w=92,shrink=0},
        D.Text{value,style=if mono then "mono" else "caption",wrap=true,min_w=0,grow=1},
    }
end
function D.heading(icon,title,trail)
    return ui.row{
        w_full=true,gap="$space.2",items="center",color="$text.secondary",
        D.Icon{name=icon,size=16},
        D.Text{title,weight="$font.weight.medium",grow=1,min_w=0,wrap=true},
        trail,
    }
end
function D.action(label,icon,click,disabled,tone)
    return D.Button{
        label=label,size="sm",tone=tone or "secondary",disabled=disabled,on_click=click,
        if icon then D.Icon{name=icon,size=14} else nil,
        label,
    }
end
function D.icon(icon,label,click,disabled)
    return D.IconButton{icon=icon,label=label,on_click=click,disabled=disabled}
end
function D.options(list)
    local result={}
    for _,v in ipairs(list or {}) do
        table.insert(result,{value=v,label=tostring(v)})
    end
    return result
end
function D.when(m,controller,action,invalid)
    return function()
        return m.locked() or not m.running() or not m.has(controller,action) or (if invalid then invalid() else false)
    end
end
function D.capabilities(m)
    local chips={}
    for _,item in ipairs({{"computer","Desktop","monitor"},{"browser","Browser","global"},{"terminal","Terminal","terminal"}}) do
        local c,label,icon=item[1],item[2],item[3]
        table.insert(chips,ui.presence(function()
            for k,enabled in pairs(m.state:get().capabilities or {}) do
                if enabled and string.sub(k,1,#c+1) == c.."." then return "available" end
            end
            return "unavailable"
        end,function(status)
            local on=status=="available"
            return D.Badge{
                label,icon=icon,size="md",tone=if on then "success" else "neutral",
                tooltip=if on then label.." controller available" else label.." controller unavailable",
            }
        end))
    end
    return D.row(table.unpack(chips))
end
return D
