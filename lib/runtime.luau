-- One local selection, one pending or executing action. All controller context
-- is volatile and discarded when the selected sandbox, target or session changes.
local Policy=require("./policy")
local Routes=require("./routes")
local M={}
local function fail(error,code)
    return {ok=false,error=error,code=code or "invalid_request"}
end
local function active(session)
    return session and session.status=="running" and session.id or nil
end
local function count(n,min,max,default)
    if type(n)~="number" or n~=n then return default end
    return math.clamp(math.floor(n),min,max)
end
local unknown="The outcome is unknown. Refresh and inspect the target before retrying."
local function outputStatus(r)
    if r.ok then return "completed" end
    if r.code=="outcome_unknown" or r.code=="expired" or r.code=="denied" then return r.code end
    return "failed"
end

function M.new(client,env)
    local now,emit=env.now,env.emit
    local config=env.load() or {}
    local timeout=count(config.timeout,10,120,45)
    local limit=count(config.history_limit,10,100,30)
    local s={ok=true,sandbox=config.selected or "",installed=false,ready=false,
        requests={},history={},capabilities={},sandboxes={},busy=false}
    local pending,running,picture
    local serial=0
    local replies={}
    local function save()
        config.timeout,config.history_limit,config.selected=timeout,limit,s.sandbox
        env.save(config)
    end
    local function clear()
        s.observation,picture,s.browser_session_id,s.browser,s.browser_sessions,s.terminal=nil,nil,nil,nil,nil,nil
    end
    local function invalidate()
        s.session,s.requests,s.capabilities,s.ready,s.target,s.sandbox_state=nil,{},{},false,nil,nil
        clear()
    end
    local function record(controller,action,sandbox,session_id,owner)
        serial+=1
        local id=`n{now()}-{math.random(100000,999999)}-{serial}`
        local entry={id=id,controller=controller,action=action,sandbox=sandbox,session_id=session_id,
            at=now(),status="running"}
        table.insert(s.history,1,entry)
        replies[id]={entry=entry,owner=owner,clock=os.clock()}
        return entry
    end
    local function trim()
        for i=#s.history,1,-1 do
            local row=s.history[i]
            local job=replies[row.id]
            if i>limit and row.status~="running" and row.status~="pending" then
                table.remove(s.history,i)
                replies[row.id]=nil
            elseif job and job.untilTime and now()>=job.untilTime then
                job.result=nil
            end
        end
    end
    -- One cleanup task for the result cache, even when many reads complete together.
    local cleanupAt
    local function cleanLater()
        if not env.defer or cleanupAt then return end
        local nextExpiry
        for _,job in pairs(replies) do
            if job.result and (not nextExpiry or job.untilTime<nextExpiry) then nextExpiry=job.untilTime end
        end
        if nextExpiry then
            cleanupAt=nextExpiry
            env.defer(math.max(1,nextExpiry-now()),function()
                cleanupAt=nil
                trim()
                cleanLater()
            end)
        end
    end
    local function finish(row,result)
        local job=replies[row.id]
        local status=outputStatus(result)
        row.duration_ms=math.max(0,math.floor((os.clock()-job.clock)*1000+0.5))
        row.status=status
        row.error=result.error
        row.code=result.code
        result.id=row.id
        result.status=status
        result.sandbox=row.sandbox
        result.session_id=result.session_id or (result.session and result.session.id) or row.session_id
        if status=="outcome_unknown" then
            s.needs_refresh=true
            s.error=unknown
            s.observation,picture,s.browser=nil,nil,nil
        end
        if result.ok then s.last_success=now() end
        -- Output is never added to history. An originating chat can collect
        -- the result briefly even if it missed the completion notification.
        if job.owner then
            job.result=result
            job.untilTime=now()+120
        end
        trim()
        cleanLater()
        return result
    end
    local function status(id,owner)
        trim()
        local job=replies[id]
        if not job or job.owner~=owner then
            return fail("Request missing, expired or service restarted. Inspect the target before retrying.","unknown")
        end
        local row=job.entry
        if job.result then return job.result end
        return {ok=row.status=="pending" or row.status=="running" or row.status=="completed",
            status=row.status,action=row.action,controller=row.controller,sandbox=row.sandbox,id=id,
            session_id=row.session_id,error=row.error,code=row.code,expires=row.expires}
    end
    local function drop(message,code)
        local p=pending
        pending=nil
        local answer=finish(replies[p.id].entry,fail(message,code))
        emit()
        return answer
    end
    local function expire()
        if pending and now()>=pending.expires and not s.busy then drop("Approval expired. Request the action again.","expired") end
        if running and now()>=running.deadline then
            local id=running.id
            running=nil
            finish(replies[id].entry,fail(unknown,"outcome_unknown"))
            emit()
        end
    end
    local function snapshot()
        expire()
        trim()
        local snap=table.clone(s)
        snap.pending=pending
        snap.busy=s.busy or running~=nil
        return snap
    end
    local function refresh(selected)
        local d=client.discover(timeout)
        s.installed,s.version,s.sandboxes=d.installed==true or d.ok,d.version,d.sandboxes or {}
        s.error,s.note=d.error,nil
        if not d.ok then
            invalidate()
            return d
        end
        local name=selected or s.sandbox
        local found
        for _,item in ipairs(s.sandboxes) do
            if item.id==name then
                found=item
                break
            end
        end
        if not found then
            for _,item in ipairs(s.sandboxes) do
                if item.name==name and name~="" then
                    found=item
                    break
                end
            end
        end
        if not found then
            invalidate()
            if name~="" then s.error="The selected Lite sandbox is unavailable. Select another one or check its type." end
            return d
        end
        if s.sandbox~=found.id or s.target~=found.linked_vm then invalidate() end
        s.sandbox,s.target,s.sandbox_state=found.id,found.linked_vm,found.state
        save()
        if not s.target or s.target=="" then
            invalidate()
            s.sandbox_state=found.state
            s.error="Link an existing target in NOCA, then refresh."
            return d
        end
        local cat=client.capabilities(s.sandbox,timeout)
        s.capabilities=Routes.catalog(cat)
        s.ready=cat.ok and next(s.capabilities)~=nil
        if not s.ready then s.error=cat.error or "No supported controllers were reported." end
        local r=client.status(s.sandbox,timeout)
        if active(s.session)~=active(r.session) then clear() end
        s.session,s.requests=r.session,r.requests or {}
        if not r.ok and r.code~="session_not_found" then
            s.ready=false
            s.error=r.error
        else
            s.needs_refresh=nil
            s.last_success=now()
        end
        return d
    end
    local function bind(input,a)
        if a.action=="create" then
            for _,item in ipairs(s.sandboxes) do
                if item.id==input.sandbox or item.name==input.sandbox then return "This sandbox already exists." end
            end
            return Policy.check(s,a,now())
        end
        if s.sandbox~=input.sandbox then return "Choose this sandbox in the local NOCA Lite window first." end
        if s.needs_refresh then return unknown end
        if a.action=="start" then
            if active(s.session) then return "A Lite session is already running. Inspect it first." end
        elseif not input.session_id or input.session_id~=active(s.session) then
            return "The selected session changed. Refresh and inspect its identity."
        end
        return Policy.check(s,a,now())
    end

    -- NOCA resolves the active session at dispatch. Check it as late as
    -- possible. Never try to replace an unexpected session or retry a send.
    local function preflight(box,sid,target,a,checkCatalog)
        if a.action=="create" then return nil end
        local t=math.min(timeout,25)
        if checkCatalog and a.controller~="session" then
            local cat=client.capabilities(box,t)
            if not cat.ok or not Routes.available(cat,a) then return fail(cat.error or "The controller is no longer available.") end
        end
        local info=client.info(box,t)
        if not info.ok then return info end
        local item=info.sandbox
        if not item or item.id~=box or item.interface~="lite" or item.linked_vm~=target or not target or target=="" then
            invalidate()
            return fail("The target link changed. Refresh and check the new target.","target_changed")
        end
        local r=client.status(box,t)
        if not r.ok and not (a.action=="start" and r.code=="session_not_found") then return r end
        if active(r.session)~=sid then
            clear()
            s.session,s.requests=r.session,r.requests or {}
            return fail("The running session changed. Refresh before requesting another action.","session_changed")
        end
        s.session,s.requests=r.session,r.requests or {}
        return nil
    end

    local function apply(a,r)
        if a.controller=="session" then
            if not r.ok then return end
            if a.action=="create" then
                invalidate()
                s.sandbox=r.sandbox and (if type(r.sandbox)=="table" then r.sandbox.id else r.sandbox) or s.sandbox
                save()
                s.note="Sandbox created. Link an existing target in NOCA and refresh."
            else
                clear()
                s.session,s.requests=r.session,{}
            end
        elseif a.controller=="browser" then
            local body=r.body or {}
            if not r.ok or Routes.mutating(a) then s.browser=nil end
            if r.ok and a.action=="list" then
                s.browser_sessions=body.sessions or {}
                if not table.find(s.browser_sessions,s.browser_session_id) then s.browser_session_id,s.browser=nil,nil end
            elseif r.ok and a.action=="cleanup" then
                s.browser_session_id,s.browser_sessions=nil,nil
            elseif r.ok then
                s.browser_session_id=r.browser_session_id or a.browser_session_id or body.session_id
                if a.action=="state" then
                    s.browser=table.clone(body)
                    s.browser.expires=now()+90
                end
            elseif r.status_code==404 then s.browser_session_id=nil end
        elseif a.controller=="terminal" then
            local old=s.terminal or {}
            local b=table.clone(r.body or {})
            if a.action=="cwd" and r.ok then
                old.working_directory=b.working_directory
                s.terminal=old
            else
                b.working_directory=b.working_directory or old.working_directory
                b.operation_id=b.operation_id or a.operation_id
                b.status=b.status or outputStatus(r)
                b.error=b.error or r.error
                s.terminal=b
            end
        end
    end

    local function read(input,a,owner)
        local bad=preflight(input.sandbox,input.session_id,s.target,a,false)
        if bad then return bad end
        if a.action=="capture" then
            s.observation,picture=nil,nil
            local t=now()
            local r=client.capture(input.sandbox,input.session_id,timeout)
            if not r.ok then return r end
            picture=r.screenshot
            r.screenshot=nil
            r.at,r.expires=t,t+30
            s.observation={state_id=r.state_id,width=r.width,height=r.height,at=t,expires=t+30}
            if owner then
                r.image_path=env.publish(picture)
                r.image_available_to_agent=r.image_path~=nil
                if r.image_path then
                    r.image_expires=now()+90
                    r.message="Open image_path with your local image reader. Only act on a fresh observation."
                else
                    r.message="The operator needs noca-lite-image on PATH for a local PNG. The capture is visible in the NOCA Lite panel."
                end
            end
            return r
        end
        local r=client.send(input.sandbox,input.session_id,a,timeout)
        apply(a,r)
        r.untrusted=true
        return r
    end

    local function stage(input,a,owner)
        local e=record(a.controller,a.action,input.sandbox,input.session_id,owner)
        local expires=now()+120
        if a.state_id then expires=math.min(expires,s.observation.expires) end
        if a.index or a.target_id then expires=math.min(expires,s.browser.expires) end
        e.status,e.expires="pending",expires
        pending={id=e.id,controller=a.controller,action=a.action,sandbox=input.sandbox,
            target=if a.action=="create" then "Local NOCA gateway" else s.target,
            session_id=input.session_id,origin=if owner then "Agent" else "You",
            expires=expires,args=Policy.copy(a),timeout=timeout}
        trim()
        if env.defer then env.defer(expires-now(),expire) end
        emit()
        return {ok=true,id=e.id,status="pending",sandbox=input.sandbox,session_id=input.session_id,
            target=pending.target,expires=expires,message="Waiting for human approval in NOCA Lite."}
    end

    local function decide(input)
        if not pending or pending.id~=input.id or s.busy or running then
            return fail("This request is no longer waiting for approval.","stale_request")
        end
        if input.approve==false then
            local r=drop("Request denied.","denied")
            return {ok=true,id=r.id,status="denied"}
        end
        local p=pending
        if input.approve~=true or not Policy.only(input,{id=true,approve=true,review=true}) or not Policy.same(input.review,p) then
            return drop("The reviewed arguments changed. Request the action again.","expired")
        end
        s.busy=true
        local ok,bad=pcall(preflight,p.sandbox,p.session_id,p.target,p.args,true)
        s.busy=false
        if not ok then return drop("Could not verify the current target.","failed") end
        if bad then return drop(bad.error,bad.code) end
        if now()>=p.expires then return drop("Review expired. Request the action again.","expired") end
        local reason=bind(p,p.args)
        if reason then return drop(reason,"expired") end
        -- Consume before returning. A second window can never claim this request.
        pending=nil
        local job=replies[p.id]
        job.entry.status,job.clock="running",os.clock()
        local ttl=p.timeout+45
        running={id=p.id,deadline=now()+ttl,action=p.args}
        s.observation,picture,s.browser=nil,nil,nil
        if env.defer then env.defer(ttl,expire) end
        emit()
        return {ok=true,review=p}
    end
    local function complete(input)
        if not running or running.id~=input.id then return fail(unknown,"outcome_unknown") end
        local r=input.result
        local row=replies[running.id].entry
        if type(r)~="table" or type(r.ok)~="boolean"
            or (r.ok and r.sandbox~=row.sandbox)
            or (r.ok and row.session_id and r.session_id~=row.session_id) then
            r=fail(unknown,"outcome_unknown")
        end
        apply(running.action,r)
        running=nil
        local out=finish(row,r)
        emit()
        return out
    end
    local function configure(a)
        if a.sandbox and a.sandbox~="" and not Routes.valid_target(a.sandbox) then
            return fail("Set a valid sandbox name or clear the default in Settings.")
        end
        if (a.sandbox or "")~=(config.default or "") then
            if pending or running or s.busy then return fail("Finish the current request before changing sandboxes.") end
            invalidate()
            config.default=a.sandbox or ""
            s.sandbox=config.default
        end
        timeout=count(a.timeout,10,120,45)
        limit=count(a.history_limit,10,100,30)
        save()
        return snapshot()
    end
    local function doRead(input,a,owner)
        if not s.ready and s.sandbox~="" and s.sandbox==input.sandbox then refresh() end
        local reason=bind(input,a)
        if reason then return fail(reason) end
        return read(input,a,owner)
    end
    local function job(kind,a,owner)
        if kind=="discover" then
            local d=refresh()
            return {ok=d.ok,installed=d.installed,version=d.version,sandboxes=d.sandboxes,error=d.error or s.error,code=d.code,
                selected=s.sandbox,target=s.target,session=s.session,ready=s.ready,capabilities=s.capabilities,untrusted=true}
        elseif kind=="status" then
            return client.status(a.sandbox,timeout,a.session_id)
        else
            local action,reason=Policy.parse(a,false)
            if not action then return fail(reason) end
            return doRead(a,action,owner)
        end
    end
    local function submit(kind,a,owner)
        if s.busy or running or pending then return fail("Finish the current request first.","busy") end
        if kind=="read" then
            local valid,reason=Policy.parse(a,false)
            if not valid then return fail(reason) end
        end
        local row=record(a.controller or "session",a.action or kind,a.sandbox or s.sandbox,a.session_id,owner)
        s.busy=true
        local result
        local function run()
            local ok,r=pcall(job,kind,a,owner)
            s.busy=false
            if not ok then r=fail("NOCA could not finish this request. Refresh the session.","failed") end
            result=finish(row,r)
            emit()
        end
        if not owner then
            run()
            return result
        end
        -- Broker has a 30 s limit. Fast reads return directly. A slower read
        -- outlives the original tool call and is collected via action_status.
        env.spawn(run)
        for _=1,20 do
            if result then return result end
            env.wait(0.2)
        end
        return result or {ok=true,status="running",id=row.id,sandbox=row.sandbox,session_id=row.session_id,
            message="Check noca_action_status with this id."}
    end
    local function request(a,owner)
        if s.busy or pending or running then return fail("Finish the current request first.","busy") end
        local action,err=Policy.parse(a,true)
        if not action then return fail(err) end
        if not s.ready and a.sandbox==s.sandbox and action.action~="create" then
            return fail("Refresh the sandbox or call noca_discover before requesting changes.","refresh_required")
        end
        if action.action=="start" and a.sandbox==s.sandbox and active(s.session) then
            return {ok=false,code="session_running",session=s.session,session_id=s.session.id,
                error="A Lite session is already running. Inspect the active session."}
        end
        local reason=bind(a,action)
        if reason then return fail(reason) end
        return stage(a,action,owner)
    end

    local function window(method,a)
        expire()
        if type(a)~="table" then return fail("Expected an object.") end
        if method=="snapshot" then return snapshot() end
        if method=="image" then
            if not s.observation or a.state_id~=s.observation.state_id then return fail("Capture again.") end
            return {ok=true,screenshot=picture}
        elseif method=="configure" then return configure(a)
        elseif method=="decision" then return decide(a)
        elseif method=="complete" then return complete(a)
        elseif method=="request" then return request(a)
        elseif method=="capture" or method=="read" then
            if method=="capture" then a={controller="computer",action="capture",sandbox=a.sandbox,session_id=a.session_id} end
            return submit("read",a)
        elseif method=="refresh" or method=="select" then
            if s.busy or running or pending then return snapshot() end
            if method=="select" and not Routes.valid_target(a.sandbox) then return fail("Select a valid sandbox.") end
            s.busy=true
            local ok=pcall(refresh,if method=="select" then a.sandbox else nil)
            s.busy=false
            if not ok then
                invalidate()
                s.error="Could not read NOCA state. Check the gateway."
            end
            emit()
            return snapshot()
        end
        return fail("Unknown service method.")
    end

    local function tool(name,args,owner)
        expire()
        if type(args)~="table" or args.controller~=nil then return fail("Invalid tool arguments.") end
        local a=table.clone(args)
        if name=="noca_action_status" and type(a.id)=="string" and Policy.only(a,{id=true}) then
            return status(a.id,owner)
        elseif name=="noca_discover" and not next(a) then
            return submit("discover",a,owner)
        elseif name=="noca_session_status" and Policy.only(a,{sandbox=true,session_id=true}) and Routes.valid_target(a.sandbox) then
            return submit("status",a,owner)
        end
        if not Routes.valid_target(a.sandbox) then return fail("Provide a valid sandbox ID.") end
        if name=="noca_session_start" or name=="noca_session_end" then
            if a.action~=nil then return fail("Unexpected action.") end
            a.controller="session"
            a.action=if name=="noca_session_start" then "start" else "end"
            return request(a,owner)
        elseif name=="noca_desktop_action" then a.controller="computer"
        elseif name=="noca_browser_action" then a.controller="browser"
        elseif name=="noca_terminal_execute" then a.controller="terminal"
        elseif name=="noca_desktop_view" and not a.action then
            a.controller,a.action="computer","capture"
            return submit("read",a,owner)
        elseif name=="noca_browser_state" and not a.action then
            a.controller,a.action="browser",if a.browser_session_id then "state" else "list"
            return submit("read",a,owner)
        elseif name=="noca_terminal_read" then
            a.controller="terminal"
            return submit("read",a,owner)
        else return fail("Unknown tool or invalid arguments.") end
        return request(a,owner)
    end
    return {window=window,tool=tool}
end
return M
