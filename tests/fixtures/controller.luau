-- Native NOCA protocol fixtures, shortened to fields used in the tests.
-- These are never required by the plugin or a production service.
local lite = {id="lite-1",name="lite-1",state="ready",interface="lite",
    agent="noca-agent",agent_runtime="native",linked_vm="target-1"}
local session = {session_id="s-1",status="running",request_count=2,error_count=1,
    started_at="2026-12-01T04:02:50.141Z",requests={
        {seq=1,service="computer",method="GET",path="/screenshot/",status_code=200,
            artifact="/sandbox/lite/s-1/screenshots/1.png",started_at="2026-12-01T04:02:53.412Z",duration_ms=80},
        {seq=2,service="terminal",method="POST",path="/file/read",status_code=404,
            started_at="2026-12-01T04:03:02.201Z",duration_ms=18},
    }}
local function response(body,http)
    return {session_id="s-1",seq=3,status_code=http or 200,body=body,
        headers={Authorization="Bearer invalid-example"}}
end
local function report(status,cleanup,err)
    return response({ok=true,data={base_state_id="state_abc123",results={{
        index=0,action="click",admitted=true,grounded=true,dispatched=status=="dispatched",execution={status=status},error=err,
        cleanup={status=cleanup or "not_needed"},verification={status="not_requested"},
    }}}})
end
return {
    list={sandboxes={lite,{id="regular",interface="regular"},
        {id="obsolete",interface="lite",agent="noca (recreate required)"}}},
    info={sandbox=lite}, create={sandbox={id="new-box",interface="lite",state="provisioning"}},
    session=session,ended={session_id="s-1",status="interrupted",request_count=3},
    start={ok=true,data=session}, failure={ok=false,error={message="secret"}},
    catalog={version=2,tools={
        {name="terminal.working_directory_get",service="terminal",method="GET",path="/command/working-directory",mutating=false,available=true},
        {name="computer.screenshot",service="computer",method="GET",path="/screenshot/",mutating=false,available=true},
        {name="computer.mouse_click",service="computer",method="POST",path="/mouse/click",mutating=true,available=false},
        {name="browser.navigate",service="browser",method="POST",path="/navigation/go_to_url",mutating=false,available=true},
        {name="terminal.operation_cancel",service="terminal",method="DELETE",path="/operation/{operation_id}",mutating=true,available=true},
    }},
    screenshot={session_id="s-1",seq=1,state_id="state_abc123",width=2,height=2,media_type="image/png",
        screenshot="iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGP4z8DwH4QZYAwAR8oH+WdZbrcAAAAASUVORK5CYII="},
    cwd=response({working_directory="/home/test"}),
    http=response({detail="secret"},403),missing=response({detail="session not found"},404),
    refused=response({success=false,error="secret"}),
    stale=response({ok=false,error={code="state_expired"}},409),
    browser=response({result={title="Catalog",url="https://example.org/a",
        interactive_elements="[2]<input/>\n  [5] <button>Submit\nNo item [6]\n[7] text\n\t|SHADOW(open)|*|SCROLL[8]<div>\n|SHADOW(closed)||scroll element[9]<div>\n*[10]<button>\n[5]<button>",
        tabs={{target_id="T1"},{target_id="T2"}},current_target_id="T1",help="[0], [1], [2]"},screenshot="sensitive"}),
    listBrowser=response({sessions={{session_id="browser-1"},{session_id="browser-2"}}}),
    browserLaunch=response({session_id="browser-1"}),
    navigated=response({result="Navigated to https://example.org/a"}),
    input=response({result="Inputted plain text to element with index 2"}),
    succeeded=report("dispatched"), uncertain=report("unknown"), rejected=report("refused"),
    errorAfterDispatch=report("dispatched","not_needed",{code="internal_error"}),
    partial=report("dispatched","partial"), empty=response({ok=true,data={}}),
    write=response({success=true,output="File written successfully",return_code=0}),
    execute=response({success=true,output="results\nwarning",return_code=0,working_directory="/home/test"}),
    timeout=response({success=false,error="Command timed out after 28 seconds",return_code=1}),
    nonzero=response({success=false,error="Command exited with status 8",output="failed",return_code=8}),
    async=response({operation_id="op-1",status="started",operation_type="command"}),
    operation=response({operation_id="op-1",status="completed",command="secret",
        result={success=true,return_code=0,output="Bearer invalid-example\nhello"}}),
    cancelled=response({message="Operation op-1 cancelled successfully"}),
}
