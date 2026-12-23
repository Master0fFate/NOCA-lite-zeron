local D=require("./common")
local Review=require("./review")
return ui.component(function(props)
    local m=props.model
    local chosen=ui.use_state("")
    local url=ui.use_state("")
    local tab=ui.use_state("")
    local index=ui.use_state(-1)
    local text=ui.use_state("")
    local function session()
        return m.state:get().browser_session_id or ""
    end
    local function page()
        return m.state:get().browser or {}
    end
    local expired=D.expired(page)
    local function missing()
        return chosen:get()==""
    end
    local function disabled(action,more)
        return D.when(m,"browser",action,function() return missing() or (if more then more() else false) end)
    end
    local function send(action,fields,read)
        local a=fields or {}
        if action~="list" and action~="initiate" then a.browser_session_id=chosen:peek() end
        m.send("browser",action,a,read)
    end
    local function elements()
        return page().indices or {}
    end
    local function tabs()
        return page().tabs or {}
    end
    local function stale()
        return expired() or session()~=chosen:get() or not table.find(elements(),index:get())
    end
    local function wrongTab()
        return expired() or session()~=chosen:get() or not table.find(tabs(),tab:get())
    end
    local last,previous
    ui.effect(function()
        local id=session()
        local expires=page().expires
        if id~=last then chosen:set(id) end
        if id~=last or expires~=previous then
            index:set(-1)
            tab:set("")
            last,previous=id,expires
        end
    end)
    return D.stack(
        D.card(
            D.heading("global","Browser",D.icon("refresh","Find browser sessions",function() send("list",nil,true) end,D.when(m,"browser","list"))),
            D.Select{name="Browser session",value=chosen,placeholder="Choose a browser session",w_full=true,size="sm",options=function()
                local ids=table.clone(m.state:get().browser_sessions or {})
                if session()~="" and not table.find(ids,session()) then table.insert(ids,session()) end
                return D.options(ids)
            end,on_change=function(id)
                chosen:set(id)
                index:set(-1)
                tab:set("")
                if m.has("browser","state") then send("state",nil,true) end
            end,disabled=m.locked},
            D.row(
                D.action("Inspect","eye",function() send("state",nil,true) end,disabled("state"),"accent"),
                D.action("Start browser","plus",function() send("initiate") end,D.when(m,"browser","initiate")),
                D.icon("close-circle","Close browser session",function() send("cleanup") end,disabled("cleanup"))
            ),
            ui.show(missing,D.caption("Find an existing browser session or start one to inspect a page.")),
            ui.show(expired,D.caption("Inspect again to refresh the element and tab references.","primary")),
            ui.show(function() return not missing() end,function()
                return D.stack(
                    D.Field{value=url,placeholder="https://example.com",name="Destination URL",size="sm",w_full=true,inputmode="url"},
                    D.row(
                        D.icon("arrow-left","Go back",function() send("back") end,disabled("back")),
                        D.icon("refresh","Reload page",function() send("refresh") end,disabled("refresh")),
                        D.action("Navigate",nil,function() send("navigate",{url=url:peek()}) end,disabled("navigate",function() return url:get()=="" end)),
                        D.action("New tab","plus",function() send("open_tab",{url=if url:peek()~="" then url:peek() else nil}) end,disabled("open_tab"))
                    ),
                    ui.show(function() return session()==chosen:get() and #tabs()>0 end,function()
                        return D.stack(
                            D.Select{value=tab,name="Tab ID",placeholder="Select a tab",w_full=true,size="sm",options=function() return D.options(tabs()) end},
                            D.row(
                                D.action("Switch tab",nil,function() send("switch_tab",{target_id=tab:peek()}) end,disabled("switch_tab",wrongTab)),
                                D.action("Close tab",nil,function() send("close_tab",{target_id=tab:peek()}) end,disabled("close_tab",wrongTab))
                            )
                        )
                    end)
                )
            end)
        ),
        ui.show(function() return not missing() and session()==chosen:get() and m.state:get().browser~=nil end,function()
            return D.card(
                D.heading("document","Page state"),
                D.meta("Title",function() return page().title or "Untitled" end),
                D.meta("URL",function() return page().url or "—" end),
                D.caption("Indexed page content · untrusted"),
                ui.scroll{w_full=true,max_h=250,D.code(function() return page().result or "No indexed content." end)},
                ui.show(function() return #elements()>0 end,function()
                    return D.stack(
                        D.Select{value=index,name="Element index",placeholder="Choose an element index",options=function() return D.options(elements()) end,w_full=true,size="sm"},
                        D.Field{value=text,placeholder="Text to enter",name="Element text",size="sm",w_full=true},
                        D.row(
                            D.action("Click element","cursor",function() send("click",{index=index:peek()}) end,disabled("click",stale)),
                            D.action("Enter text","keyboard",function()
                                send("input",{index=index:peek(),text=text:peek()})
                                text:set("")
                            end,disabled("input",function() return stale() or text:get()=="" end))
                        )
                    )
                end,D.caption("No element indices were returned."))
            )
        end),
        Review.recent(m,"browser",4)
    )
end)
