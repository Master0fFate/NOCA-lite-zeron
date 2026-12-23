-- Run the real UI model without a window. Only reactive primitives,
-- the service transport and the positive-click executor are replaced.
local makeModel = require("../ui/model")
local cleanups, timers, reported, calls, executions = {}, {}, {}, {}, {}
local changed, settingsChanged

local function state(_,initial)
    local value=initial
    return {
        get=function() return value end,
        peek=function() return value end,
        set=function(_,v) value=v end,
    }
end
local settings={
    sandbox=state("", "design-lab"),timeout=state("",45),
    refresh=state("","manual"),history_limit=state("",30),
}
local mockUI={
    state=state,
    on_cleanup=function(f) table.insert(cleanups,f) end,
    after=function(ms,fn)
        assert(ms==0)
        table.insert(timers,fn)
    end,
    decode_image=function(url)
        assert(url=="encoded!")
        return {after=function(_,cb) cb({w=1024,h=768}) end}
    end,
}
-- Luau's CLI isolates globals by module. Bind ui in this test VM only.
getfenv(makeModel).ui=mockUI
local service={
    call=function(_,operation,args)
        return {after=function(_,success,fail)
            table.insert(calls,{op=operation,args=args,success=success,fail=fail})
        end}
    end,
    on=function(_,event,f) assert(event=="changed") changed=f end,
}
local zeron={
    service=function() return service end,
    setting=function(id) return settings[id] end,
    set_status=function(id,data)
        assert(id=="sandbox")
        table.insert(reported,data)
    end,
    on_setting=function(fn) settingsChanged=fn end,
    reason=function(err) return err end,
}
local function execute(_,p,done)
    table.insert(executions,{review=p,done=done})
end
local model=makeModel(zeron,execute)
local function complete(name,result,err)
    local call=table.remove(calls,1)
    assert(call and call.op==name,tostring(call and call.op).." does not match "..name)
    if err then call.fail(err) else call.success(result) end
    return call.args
end
local function frame()
    for _=1,#timers do table.remove(timers,1)() end
end
local s={
    installed=true,ready=true,session={id="active",status="running"},
    sandbox="design-lab",capabilities={["computer.capture"]=true},
}
local function pending(id,expires)
    local snapshot=table.clone(s)
    snapshot.pending={
        id=id,sandbox=s.sandbox,session_id=s.session.id,expires=expires or os.time()+120,
        controller="terminal",action="execute",args={command="pwd"},
    }
    return snapshot
end

-- Page and side panel share one connection, refresh and settings status.
model.watch()
model.watch()
local config=complete("configure",s)
assert(config.timeout==45 and config.refresh=="manual" and config.history_limit==30)
frame()
complete("refresh",s)
assert(#calls==0 and #reported==1 and model.running())

-- Inputs sent for review identify the active session. A second click while
-- waiting for the reply cannot enqueue a second request.
model.send("terminal","execute",{command="pwd"})
model.send("terminal","execute",{command="pwd"})
local first=pending("first")
changed()
changed()
local request=complete("request",{ok=true,id="first"})
assert(request.command=="pwd" and request.sandbox==s.sandbox and request.session_id=="active")
complete("snapshot",first)
assert(#reported==1 and #executions==0 and model.locked())
model.decide({id="wrong"},true)
assert(#executions==0 and #calls==0)
model.decide(first.pending,false)
assert(complete("decision",{ok=true,status="denied"}).approve==false)
complete("snapshot",s)
assert(#executions==0 and not model.locked())

-- Expiry cannot trigger execution. Updated settings reach the service once.
local expired=pending("expired",os.time()-1)
changed()
complete("snapshot",expired)
model.decide(expired.pending,true)
assert(#executions==0 and model.problem:peek()~="")
complete("snapshot",s)
settings.refresh:set("after")
settingsChanged()
assert(complete("configure",s).refresh=="after")
frame()
complete("refresh",s)

-- An agent request is executed once, using the exact displayed record.
-- Recapture happens only after successful completion on the same session.
local second=pending("second")
changed()
complete("snapshot",second)
model.decide(second.pending,true)
model.decide(second.pending,true)
assert(#executions==1 and executions[1].review==second.pending)
executions[1].done({ok=true,status="completed"})
complete("snapshot",s)
frame()
assert(complete("capture",{ok=true}).session_id=="active")
local captured=table.clone(s)
captured.observation={at=os.time(),state_id="a",width=1024,height=768}
complete("snapshot",captured)
assert(complete("image",{ok=true,screenshot="encoded!"}).state_id=="a")
assert(model.decoded:get()=="a" and model.picture:get().w==1024)

-- Closing one view leaves the other active. A service timeout is shown
-- without replaying the request. The final close releases the bitmap.
table.remove(cleanups,1)()
assert(model.decoded:get()=="a")
model.send("terminal","execute",{command="pwd"})
complete("request",nil,"timeout")
frame()
assert(model.problem:peek()~="" and not model.working() and #calls==0)
table.remove(cleanups,1)()
changed()
assert(#calls==0 and model.decoded:get()=="" and model.picture:get()==nil)
print("UI model passed: shared views, settings, approval, denial, expiry, recapture, timeout and cleanup")
