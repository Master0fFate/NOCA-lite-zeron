local Client = require("../lib/client")
local Routes = require("../lib/routes")
local fixtures = require("./fixtures/controller")
local function equal(a,b) assert(a==b,tostring(a).." ~= "..tostring(b)) end
local calls, replies, bodies = {},{},{}
local function run(argv,timeout)
    table.insert(calls,{args=argv,timeout=timeout})
    assert(#replies>0,"Unexpected NOCA invocation")
    local nextReply = table.remove(replies,1)
    if nextReply == "missing" then error("missing executable") end
    return nextReply
end
local function decode(key) return assert(fixtures[key],"invalid JSON") end
local function encode(body)
    table.insert(bodies,body)
    return '{"test":true}'
end
local client = Client.new(run,decode,encode)
local function result(stdout,status,stderr)
    table.insert(replies,{status=status or 0,stdout=stdout,stderr=stderr or ""})
end
local function flag(k)
    local args = calls[#calls].args
    local i=table.find(args,k)
    return if i then args[i+1] else nil
end
local function send(reply,a)
    result(reply)
    return client.send("lite-1","s-1",a,30)
end

-- Detection and selection
table.insert(replies,"missing")
equal(client.discover().code,"not_installed")
result("a different noca binary")
equal(client.discover().code,"unsupported_version")
result("noca 0.0.1 (commit: example, built: 2026-12-16T19:55:22Z)\n")
result("list")
local d = client.discover(999)
assert(d.ok and d.installed)
equal(d.version,"0.0.1")
equal(#d.sandboxes,1)
equal(d.sandboxes[1].linked_vm,"target-1")
equal(calls[#calls].timeout,120)
equal(calls[#calls-1].args[1],"version")
equal(calls[#calls].args[1],"--output")
result("info")
equal(client.info("lite-1",20).sandbox.linked_vm,"target-1")
result("info")
equal(client.sandbox_status("lite-1",20).sandbox.state,"ready")
result("create")
assert(client.create("new-box",90).ok)
equal(flag("--name"),"new-box")
equal(calls[#calls].args[#calls[#calls].args],"--lite")
local before = #calls
for _,bad in ipairs({"--force","../oops","x/y","",string.rep("a",129),"a b"}) do
    assert(not client.status(bad,30).ok and not client.create(bad,30).ok)
end
assert(not client.status("lite-1",30,"../s").ok)
equal(#calls,before)

-- Session and CLI handling
result("start")
local started = client.start("lite-1",20,"s-1")
assert(started.ok)
equal(started.session.id,"s-1")
equal(flag("--session-id"),"s-1")
assert(not table.find(calls[#calls].args,"--force"))
result("",2,"noca-agent: session_running: absent")
equal(client.start("lite-1",20).code,"session_running")
result("",2,"noca-agent: session_not_found: absent")
equal(client.status("lite-1",20).code,"session_not_found")
result("session")
local state = client.status("lite-1",30)
assert(state.ok and state.requests[2].failed)
equal(state.requests[1].artifact,nil)
equal(state.session.id,"s-1")
equal(flag("--limit"),"50")
result("ended")
assert(client.finish("lite-1","s-1",30).ok)
equal(flag("--status"),"interrupted")
result("ended")
equal(client.finish("lite-1","s-2",30).code,"outcome_unknown")
result("",-1)
equal(client.status("lite-1",30).code,"timeout")
result("bad")
equal(client.status("lite-1",30).code,"invalid_json")
result("failure")
assert(not client.status("lite-1",30).ok)
result("",1,"password=secret")
assert(not client.status("lite-1",30).error:find("secret",1,true))
result("catalog")
local cap = client.capabilities("lite-1",30)
local available = Routes.catalog(cap)
assert(available["computer.capture"] and available["terminal.cwd"])
assert(not available["computer.click"] and not available["browser.navigate"])
assert(Routes.available(cap,{controller="terminal",action="cancel"}))

-- Typed inputs. Unreviewed extra fields, traversal, changed routes and
-- arbitrary request bodies cannot reach the runner.
before = #calls
for _,bad in ipairs({
    {controller="unknown",action="read"},
    {controller="browser",action="navigate",url="file:///tmp/no",browser_session_id="1"},
    {controller="browser",action="navigate",url="https://some:pass@example.com",browser_session_id="1"},
    {controller="computer",action="key",key="a",state_id="../x"},
    {controller="computer",action="hotkey",keys={"ctrl","token=value"},state_id="state_abc123"},
    {controller="computer",action="hotkey",keys={"ctrl","\226\128\174"},state_id="state_abc123"},
    {controller="computer",action="click",x=0.1,y=4,state_id="state_abc123"},
    {controller="terminal",action="read",path="../no"},
    {controller="terminal",action="write",path="a\\..\\x",content="x"},
    {controller="terminal",action="read",path=".noca/credentials.yaml"},
    {controller="terminal",action="cwd",method="POST"},
    {controller="terminal",action="cwd",path="/command/execute"},
    {controller="terminal",action="operation",operation_id="a?b"},
    {controller="terminal",action="cancel",operation_id="a/b"},
    {controller="terminal",action="execute",command="ok",extra=true},
}) do assert(not client.send("lite-1","s-1",bad,30).ok) end
equal(#calls,before)

-- Screenshot dimensions and desktop execution report, including HTTP 200 refusal
result("screenshot")
local view = client.capture("lite-1","s-1",30)
assert(view.ok and view.width==2 and view.height==2)
local altered = table.clone(fixtures.screenshot)
altered.width = 3
fixtures.altered = altered
result("altered")
equal(client.capture("lite-1","s-1",30).code,"invalid_image")
local click = {controller="computer",action="click",x=0,y=1,state_id=view.state_id}
local dispatched = send("succeeded",click)
assert(dispatched.ok)
equal(dispatched.body.execution,"dispatched")
equal(flag("--path"),"/mouse/click")
equal(bodies[#bodies].target.point.space,"capture_px")
equal(bodies[#bodies].target.point.x,0)
equal(send("rejected",click).code,"refused")
equal(send("uncertain",click).code,"outcome_unknown")
equal(send("empty",click).code,"outcome_unknown")
equal(send("partial",click).code,"outcome_unknown")
equal(send("errorAfterDispatch",click).code,"execution_failed")
local confirmation = fixtures.succeeded.body.data.results[1]
confirmation.dispatched = nil
equal(send("succeeded",click).code,"outcome_unknown")
confirmation.dispatched = true
equal(send("stale",click).code,"state_expired")
local keyboard={controller="computer",action="hotkey",keys={"ctrl","v"},state_id=view.state_id}
assert(send("succeeded",keyboard).ok and bodies[#bodies].target.focused)

-- Browser metadata projection excludes raw screenshots and made-up indices.
local sessions = send("listBrowser",{controller="browser",action="list"})
equal(sessions.body.sessions[1],"browser-1")
local init = send("browserLaunch",{controller="browser",action="initiate"})
equal(init.browser_session_id,"browser-1")
equal(flag("--json"),"{}")
local inspect = {controller="browser",action="state",browser_session_id=init.browser_session_id}
local browser = send("browser",inspect)
equal(browser.body.screenshot,nil)
equal(browser.body.current_target_id,"T1")
equal(table.concat(browser.body.tabs,","),"T1,T2")
equal(table.concat(browser.body.indices,","),"2,5,8,9,10")
local input = send("input",{controller="browser",action="input",browser_session_id="1",index=2,text="plain text"})
assert(input.ok and not input.body.result:find("plain text",1,true))
equal(send("missing",inspect).code,"browser_not_found")
assert(send("navigated",{controller="browser",action="navigate",browser_session_id="1",url="https://example.org/a"}).ok)
equal(bodies[#bodies].session_id,"1")

-- Terminal output, HTTP handling and uncertain command outcomes.
local cwd = {controller="terminal",action="cwd"}
local directory = send("cwd",cwd)
equal(directory.body.working_directory,"/home/test")
equal(directory.headers,nil)
equal(send("http",cwd).code,"http_error")
equal(send("refused",cwd).code,"refused")
result("cwd")
equal(client.send("lite-1","s-2",cwd,30).code,"session_changed")
local cmd = {controller="terminal",action="execute",command="printf 'one two' | cat"}
local command = send("execute",cmd)
assert(command.ok and command.body.output=="results\nwarning" and command.body.working_directory=="/home/test")
equal(bodies[#bodies].command,cmd.command)
assert(not table.find(calls[#calls].args,cmd.command))
local nonzero = send("nonzero",cmd)
assert(not nonzero.ok and nonzero.body.return_code == 8 and nonzero.code=="execution_failed")
equal(send("timeout",cmd).code,"outcome_unknown")
before = #calls
result("",-1)
equal(client.send("lite-1","s-1",cmd,30).code,"outcome_unknown")
equal(#calls,before+1)
local launched = send("async",{controller="terminal",action="execute_async",command="sleep 2"})
equal(launched.operation_id,"op-1")
local completed = send("operation",{controller="terminal",action="operation",operation_id="op-1"})
assert(completed.ok and not completed.body.command and not completed.body.output:find("invalid-example",1,true))
equal(flag("--path"),"/operation/op-1")
assert(send("cancelled",{controller="terminal",action="cancel",operation_id="op-1"}).ok)
equal(flag("--method"),"DELETE")
assert(send("write",{controller="terminal",action="write",path="test.txt",content="one\ntwo"}).ok)
equal(bodies[#bodies].content,"one\ntwo")
for _, value in ipairs({"aPi_KeY=private","Authorization: Bearer private","token=private",
    "-----BEGIN OPENSSH PRIVATE KEY-----\nprivate","https://user:private@example.org"}) do
    assert(not Routes.redact(value):find("private",1,true))
end
equal(#replies,0)
print("NOCA client and route tests passed")
