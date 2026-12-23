-- Exercise the production service, policy and client. Only the OS, clocks
-- and CLI transport are replaced. No Zeron window or controller is required.
local Runtime=require("../lib/runtime")
local Policy=require("../lib/policy")
local Client=require("../lib/client")
local coordinates=require("../ui/coordinates")
local fixtures=Policy.copy(require("./fixtures/controller"))
local now,prefs,writes,emits,published=200000,{},0,0,0
local queued,reply,async,session=nil,"execute",false,"session"
local timeDuringVerify=0
local function add(service,method,path,mutating)
    table.insert(fixtures.catalog.tools,{service=service,method=method,path=path,mutating=mutating,available=true})
end
add("computer","POST","/mouse/click",true)
add("terminal","POST","/command/execute",true)
add("terminal","POST","/command/execute-async",true)
add("terminal","GET","/operation/{operation_id}",false)
add("terminal","POST","/file/write",true)
add("terminal","POST","/file/exists",false)
fixtures.exists={session_id="s-1",seq=3,status_code=200,body={success=true,output="False"}}
add("browser","GET","/session/list",false)
add("browser","POST","/state/get_current_state",false)
add("browser","POST","/interaction/click_element",true)
add("browser","POST","/navigation/switch_tab",true)
local lastBody
local function respond(data)
    if data=="timeout" then return {status=-1} end
    return {status=0,stdout=data,stderr=""}
end
local function run(argv,t)
    assert(t and t>0 and t<=120)
    if argv[1]=="version" then return respond("noca 0.0.1") end
    assert(argv[1]=="--output" and argv[2]=="json" and not table.find(argv,"--force"))
    if argv[3]=="sandbox" then
        local verb=argv[4]
        if verb=="info" then now+=timeDuringVerify end
        if verb=="create" then writes+=1 end
        return respond(if verb=="tools" then "catalog" else verb)
    end
    if argv[4]=="view" then return respond("screenshot") end
    if argv[4]=="session" then
        if argv[5]=="status" then return respond(session) end
        writes+=1
        session=if argv[5]=="start" then "session" else "ended"
        return respond(session)
    end
    assert(argv[4]=="send")
    local path=argv[table.find(argv,"--path")+1]
    if path=="/session/list" then return respond("listBrowser") end
    if path=="/state/get_current_state" then return respond("browser") end
    if path=="/command/working-directory" then return respond("cwd") end
    if path=="/operation/op-1" and argv[table.find(argv,"--method")+1]=="GET" then return respond("operation") end
    if path=="/file/exists" then return respond("exists") end
    writes+=1
    return respond(reply)
end
local client=Client.new(run,function(k) return assert(fixtures[k]) end,function(body)
    lastBody=body
    return "{}"
end)
local env={
    now=function() return now end, emit=function() emits+=1 end,
    spawn=function(fn) if async then queued=fn else fn() end end,
    wait=function() end,
    save=function(p) prefs=Policy.copy(p) end,load=function() return Policy.copy(prefs) end,
    publish=function(data)
        assert(data==fixtures.screenshot.screenshot)
        published+=1
        return "/tmp/test.png"
    end,
}
local engine=Runtime.new(client,env)
local W=engine.window
local function snap() return Policy.copy(W("snapshot",{})) end
local function tool(name,a) return engine.tool("noca_"..name,a,"chat1") end
local function poll(r) return tool("action_status",{id=r.id}) end
local ctx={sandbox="lite-1",session_id="s-1"}
local function args(fields)
    local x=table.clone(ctx)
    for k,v in pairs(fields) do x[k]=v end
    return x
end
local function command() return tool("terminal_execute",args({action="execute",command="echo hello"})) end
local function claim(req)
    local p=snap().pending
    assert(req.ok and req.status=="pending" and p and p.id==req.id)
    return W("decision",{id=req.id,approve=true,review=p})
end
local function execute(req,answer)
    local n=writes
    local approval=claim(req)
    assert(approval.ok and writes==n,approval.error)
    assert(not W("decision",{id=req.id,approve=true,review=approval.review}).ok)
    assert(command().code=="busy")
    reply=answer
    local r=Policy.execute(client,approval.review,now)
    assert(writes==n+1)
    local result=W("complete",{id=req.id,result=r})
    assert(not W("complete",{id=req.id,result=r}).ok)
    return result
end
local function deny(r)
    assert(W("decision",{id=r.id,approve=false}).status=="denied")
    assert(poll(r).status=="denied")
end

-- Selection, settings, session conflicts and method separation.
assert(not command().ok)
assert(tool("discover",{}).installed and not snap().ready)
assert(W("select",{sandbox=ctx.sandbox}).ready)
assert(prefs.selected==ctx.sandbox and snap().target=="target-1")
assert(W("configure",{history_limit=10,timeout=42}).ok)
assert(prefs.history_limit==10 and prefs.timeout==42)
assert(tool("session_start",{sandbox=ctx.sandbox}).code=="session_running")
assert(tool("session_status",ctx).requests[2].failed)
assert(not tool("session_status",args({session_id="../bad"})).ok)
assert(not tool("terminal_read",args({action="execute",command="bad"})).ok)
assert(not tool("terminal_execute",args({action="execute",command="echo x",path="/tmp"})).ok)
assert(not tool("terminal_execute",args({action="execute",command="token=dummy"})).ok)
assert(not tool("terminal_execute",args({action="execute",command="abc\rdef"})).ok)
assert(not tool("terminal_execute",args({action="execute",command="pwd",approve=true})).ok)
assert(not tool("browser_action",args({action="click",browser_session_id="bad",index=2})).ok)
assert(not tool("desktop_action",args({action="click",x=0,y=0,state_id="state_abc123"})).ok)
local q=command()
assert(q.status=="pending" and poll(q).status=="pending" and snap().pending.timeout==42)
assert(command().code=="busy" and tool("discover",{}).code=="busy")
assert(not engine.tool("decision",{id=q.id,approve=true},"chat1").ok)
assert(not engine.tool("noca_action_status",{id=q.id},"otherChat").ok)
assert(not W("configure",{sandbox="other"}).ok)
deny(q)
assert(not W("decision",{id=q.id,approve=true}).ok and writes==0)
for _,field in ipairs({"args","session_id","sandbox","target","expires","timeout","origin"}) do
    q=command()
    local p=snap().pending
    if field=="args" then p.args.command="echo changed" else p[field]="different" end
    assert(not W("decision",{id=q.id,approve=true,review=p}).ok)
    assert(poll(q).status=="expired" and writes==0)
end
q=command()
now+=120
assert(poll(q).status=="expired")
q=command()
timeDuringVerify=125
assert(claim(q).status=="expired")
timeDuringVerify=0
q=command()
fixtures.info.sandbox.linked_vm="other"
assert(claim(q).code=="target_changed")
fixtures.info.sandbox.linked_vm="target-1"
assert(W("refresh",{}).ready)
q=command()
session="ended"
assert(claim(q).code=="session_changed" and writes==0)
session="session"
assert(W("refresh",{}).ready)

-- Terminal input, operation ID and owner-only results.
local cwd=tool("terminal_read",args({action="cwd"}))
assert(cwd.body.working_directory=="/home/test")
assert(tool("terminal_read",args({action="exists",path="test.txt"})).body.exists==false)
q=command()
local r=execute(q,"execute")
assert(r.ok and lastBody.command=="echo hello" and r.untrusted and r.body.output=="results\nwarning")
assert(poll(q).body.working_directory=="/home/test" and not snap().history[1].command)
now+=121
assert(not poll(q).body and poll(q).status=="completed")
q=tool("terminal_execute",args({action="execute_async",command="pytest"}))
r=execute(q,"async")
assert(r.operation_id=="op-1" and snap().terminal.operation_id=="op-1")
r=tool("terminal_read",args({action="operation",operation_id="op-1"}))
assert(r.untrusted and not r.body.output:find("invalid%-example"))
r=execute(tool("terminal_execute",args({action="cancel",operation_id="op-1"})),"cancelled")
assert(r.ok and r.body.status=="cancelled")
r=execute(tool("terminal_execute",args({action="write",path="/tmp/noca-test",content="ok"})),"write")
assert(r.ok and lastBody.content=="ok")

-- Observe and use one capture. A write invalidates prior UI context.
assert(W("capture",ctx).ok and published==0)
local image=tool("desktop_view",ctx)
assert(image.image_available_to_agent and image.image_path=="/tmp/test.png" and not image.screenshot)
assert(W("image",{state_id=image.state_id}).screenshot and published==1)
local click=args({action="click",x=0,y=1,state_id=image.state_id})
assert(not tool("desktop_action",args({action="click",x=2,y=1,state_id=image.state_id})).ok)
q=tool("desktop_action",click)
assert(q.expires==image.expires)
now+=30
assert(poll(q).status=="expired" and not tool("desktop_action",click).ok)
assert(tool("desktop_view",ctx).ok)
assert(execute(tool("desktop_action",click),"succeeded").ok)
assert(not snap().observation and not tool("desktop_action",click).ok)
assert(not W("image",{state_id=image.state_id}).ok)
local x,y=coordinates(1440,900,360,360,180,180)
assert(x==720 and y==450)
assert(not coordinates(1440,900,360,360,20,20))
assert(not coordinates(900,1440,360,360,20,20))
assert(not coordinates(1440,900,720,450,720,450))
x,y=coordinates(800,600,400,300,399.8,299.8)
assert(x==799 and y==599)

-- Use actual browser references only.
assert(tool("browser_state",ctx).body.sessions[1]=="browser-1")
local browser=args({browser_session_id="browser-1"})
assert(tool("browser_state",browser).body.indices[1]==2)
assert(not tool("browser_action",args({action="click",index=99,browser_session_id="browser-1"})).ok)
local bc=args({action="click",index=2,browser_session_id="browser-1"})
deny(tool("browser_action",bc))
deny(tool("browser_action",args({action="switch_tab",browser_session_id="browser-1",target_id="T1"})))
now+=90
assert(not tool("browser_action",bc).ok)
assert(tool("browser_state",browser).ok)
assert(execute(tool("browser_action",bc),"navigated").ok and not snap().browser)

-- Timeout, missing completion, recovery, slow read jobs and bounded history.
q=command()
assert(execute(q,"timeout").status=="outcome_unknown")
local previous=writes
assert(snap().needs_refresh and not command().ok and previous==writes)
assert(W("refresh",{}).ready)
q=command()
local claimed=claim(q)
now+=100
assert(poll(q).status=="outcome_unknown" and writes==previous)
now+=30
assert(Policy.execute(client,claimed.review,now).code=="expired" and writes==previous)
assert(W("refresh",{}).ready)
async=true
q=tool("discover",{})
assert(q.status=="running" and command().code=="busy")
queued()
async=false
assert(poll(q).status=="completed")
for _=1,15 do assert(tool("session_status",ctx).ok) end
assert(#snap().history==10 and poll(q).code=="unknown")
assert(execute(tool("session_end",ctx),"ended").ok)
assert(snap().session.status=="interrupted" and not command().ok)
assert(execute(tool("session_start",{sandbox="lite-1",new_session_id="s-1"}),"start").ok)
assert(snap().session.status=="running")
q=command()
engine=Runtime.new(client,env)
W=engine.window
assert(poll(q).code=="unknown" and not snap().pending and snap().sandbox=="lite-1")
assert(tool("discover",{}).ready)
assert(not W("request",{controller="session",action="create",sandbox="BAD!"}).ok)
r=execute(W("request",{controller="session",action="create",sandbox="new-box"}),"create")
assert(r.ok and snap().sandbox=="new-box" and not snap().ready and emits>0)
print("PASS runtime, approvals, controller workflows, agent jobs and coordinates")
