local D=require("./common")

return ui.component(function(props)
    local m=props.model
    local command=ui.use_state("")
    local path=ui.use_state("")
    local content=ui.use_state("")
    local mode=ui.use_state("command")
    local function result() return m.state:get().terminal or {} end
    local function send(action,fields,read) m.send("terminal",action,fields,read) end
    local function needs(action,field) return D.when(m,"terminal",action,function() return field:get()=="" end) end
    local function run(action)
        send(action,{command=command:peek()})
        command:set("")
    end
    local function output(label,key,errorTone)
        return ui.show(function() local v=result()[key] return v~=nil and v~="" end,function()
            return ui.column{w_full=true,gap="$space.1",
                D.caption(label,if errorTone then "danger" else "secondary"),
                ui.scroll{w_full=true,max_h=250,D.code(function() return tostring(result()[key] or "") end)},
            }
        end)
    end
    return D.stack(
        D.card(
            D.heading("terminal","Terminal",D.icon("refresh","Read working directory",function() send("cwd",nil,true) end,D.when(m,"terminal","cwd"))),
            D.meta("Target",function() return m.state:get().target or "Unlinked" end),
            D.meta("Directory",function() return result().working_directory or "Refresh to inspect" end,true),
            D.Tabs{value=mode,look="pill",size="sm",label="Terminal operation",options={{label="Command",value="command"},{label="Files",value="files"}}},
            ui.show(function() return mode:get()=="command" end,function()
                return D.stack(
                    D.Area{value=command,name="Terminal command",placeholder="Enter a command for review",rows=2,max_rows=6,size="sm",mono=true,w_full=true},
                    D.row(
                        D.action("Execute","action-play",function() run("execute") end,needs("execute",command),"accent"),
                        D.action("Run in background",nil,function() run("execute_async") end,needs("execute_async",command))
                    )
                )
            end,function()
                return D.stack(
                    D.Field{value=path,name="File path",placeholder="File path on target",size="sm",w_full=true},
                    D.row(
                        D.action("Read file","document",function() send("read",{path=path:peek()},true) end,needs("read",path)),
                        D.action("Check path",nil,function() send("exists",{path=path:peek()},true) end,needs("exists",path))
                    ),
                    D.Area{value=content,name="File contents",placeholder="Replacement contents",rows=3,max_rows=8,size="sm",mono=true,w_full=true},
                    D.row(D.action("Review file write","shield-check",function()
                        send("write",{path=path:peek(),content=content:peek()})
                        content:set("")
                    end,needs("write",path)))
                )
            end),
            D.caption("Commands and file changes require approval before they run.")
        ),
        D.card(
            D.heading("list","Output",D.Badge{function() return tostring(result().status or "Idle") end,size="md"}),
            ui.show(function() return result().operation_id~=nil end,function()
                return D.stack(
                    D.meta("Operation",function() return result().operation_id or "" end,true),
                    D.row(
                        D.action("Check status","refresh",function() send("operation",{operation_id=result().operation_id},true) end,D.when(m,"terminal","operation")),
                        D.action("Cancel","stop",function() send("cancel",{operation_id=result().operation_id}) end,
                            D.when(m,"terminal","cancel",function()
                                local s=result().status
                                return s=="completed" or s=="failed" or s=="cancelled" or s=="canceled"
                            end))
                    )
                )
            end),
            ui.show(function() return result().return_code~=nil end,D.meta("Exit code",function() return tostring(result().return_code) end)),
            ui.show(function() return result().exists~=nil end,D.meta("Path exists",function() return if result().exists then "Yes" else "No" end)),
            output("Standard output","stdout"),output("Standard error","stderr",true),
            output("Controller output","output"),output("Error","error",true),
            ui.show(function()
                local t=result()
                return not (t.output or t.error or t.stdout or t.stderr or t.operation_id or t.return_code or t.exists~=nil)
            end,D.caption("Output from the latest request will appear here."))
        )
    )
end)
