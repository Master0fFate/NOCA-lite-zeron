-- Shared, window-local model. The service owns the selection and pending request.
-- All I/O is asynchronous. Multiple open views share one subscription.
return function(zeron, execute)
    local service = zeron.service()
    local state = ui.state("view", {})
    local progress = ui.state("progress", "")
    local problem = ui.state("error", "")
    local picture = ui.state("picture", nil)
    local selection = ui.state("selection", "")
    local decoded = ui.state("decoded", "")
    local m = {state=state, progress=progress, problem=problem, picture=picture, selection=selection, decoded=decoded}
    local watching, syncing, dirty, loaded = 0, false, false, false
    local configChanged, imageKey, recapture = false, nil, nil
    local lastStatus
    state:set({})
    picture:set(nil)
    decoded:set("")
    progress:set("")
    problem:set("")

    local function settings()
        return {
            sandbox = zeron.setting("sandbox"):peek() or "",
            timeout = zeron.setting("timeout"):peek() or 45,
            history_limit = zeron.setting("history_limit"):peek() or 30,
            refresh = zeron.setting("refresh"):peek() or "manual",
        }
    end
    local function imageFailed(id, message)
        if id ~= imageKey then return end
        imageKey = nil
        problem:set(message)
    end
    local function loadImage(s)
        local o = s.observation
        local id = o and o.state_id
        local key = if id then id.."|"..tostring(o.at) else nil
        if key == imageKey then return end
        imageKey = key
        picture:set(nil)
        decoded:set("")
        if not id or watching < 1 then return end
        service:call("image", {state_id=id}, {timeout=15}):after(function(res)
            if key ~= imageKey then return end
            if type(res) ~= "table" or not res.ok or type(res.screenshot) ~= "string" then
                imageFailed(key, "This capture is no longer available. Capture the desktop again.")
                return
            end
            ui.decode_image(res.screenshot):after(function(bitmap)
                if key ~= imageKey then return end
                if bitmap.w ~= o.width or bitmap.h ~= o.height then
                    imageFailed(key, "The image size differs from the observation. Capture the desktop again.")
                    return
                end
                picture:set(bitmap)
                decoded:set(id)
            end, function() imageFailed(key, "Zeron could not open this PNG. Capture the desktop again.") end)
        end, function() imageFailed(key, "Could not load this capture from the local service.") end)
    end

    local function accept(s)
        if type(s) ~= "table" then
            problem:set("The local NOCA service returned an invalid response.")
            return
        end
        if s.sandboxes or s.sandbox ~= nil or s.installed ~= nil or s.history then
            state:set(s)
            selection:set(s.sandbox or "")
            loadImage(s)
            if recapture and not s.pending and not s.busy then
                local approved=recapture
                recapture=nil
                if s.sandbox == approved.sandbox and s.session and s.session.id == approved.session_id and m.running() and m.has("computer","capture") then
                    ui.after(0,function() if watching > 0 then m.capture() end end)
                end
            end
            local status=tostring(s.ready).."|"..tostring(s.sandbox)
            if loaded and lastStatus~=status then
                lastStatus=status
                zeron.set_status("sandbox", {
                    badge=if s.ready then "Ready" else "Setup",
                    tone=if s.ready then "success" else "neutral",
                    text=if s.sandbox and s.sandbox ~= "" then "Current selection on this device · "..s.sandbox else "Select a Lite sandbox on the NOCA page or set its name here.",
                })
            end
        elseif s.error then
            problem:set(s.error)
        end
    end

    local function unavailable(err)
        local reason = zeron.reason(err)
        problem:set(if reason == "not_approved" then "Allow the plugin in Zeron settings on this device."
            elseif reason == "timeout" or reason == "interrupted" then "The service did not finish in time. Refresh the session before retrying."
            else "Cannot reach the local NOCA service ("..tostring(reason).."). Check the plugin in Settings.")
    end

    -- Coalesce notifications arriving during a foreground request. Never retry
    -- an operation because its reply was lost.
    function m.sync()
        if watching == 0 then return end
        if syncing or progress:peek() ~= "" then dirty=true return end
        syncing, dirty = true, false
        service:call("snapshot", {}, {timeout=15}):after(function(s)
            syncing=false
            if not dirty and progress:peek() == "" then accept(s) end
            if dirty then m.sync() end
        end, function(err)
            syncing=false
            unavailable(err)
        end)
    end
    local function actionDone()
        progress:set("")
        if configChanged then m.configure()
        elseif dirty then m.sync() end
    end
    local function call(method, args, label, result)
        if progress:peek() ~= "" then return end
        if syncing then dirty=true end
        progress:set(label)
        problem:set("")
        service:call(method, args, {timeout=300}):after(function(r)
            if type(r) ~= "table" then
                problem:set("The local service did not return a result. Inspect the active session before retrying.")
            elseif r.ok == false and r.error then
                problem:set(r.error)
            end
            if result then result(r) else dirty=true end
            actionDone()
        end, function(err)
            unavailable(err)
            selection:set(state:peek().sandbox or "")
            actionDone()
        end)
    end
    function m.configure()
        if progress:peek() ~= "" then configChanged=true return end
        configChanged=false
        call("configure",settings(),"Loading preferences…",function(s)
            accept(s)
            if watching > 0 and not (s and (s.pending or s.busy)) then
                ui.after(0, function() if watching > 0 then m.refresh() end end)
            end
        end)
    end
    function m.refresh()
        if state:peek().pending then m.sync() return end
        call("refresh", {}, "Checking NOCA…", function(s)
            loaded=true
            accept(s)
        end)
    end
    function m.select(id)
        call("select", {sandbox=id}, "Connecting…", function(s)
            accept(s)
            selection:set(state:peek().sandbox or "")
        end)
    end
    function m.watch()
        watching+=1
        if watching == 1 then
            m.configure()
        end
        ui.on_cleanup(function()
            watching=math.max(0,watching-1)
            if watching == 0 then
                imageKey=nil
                recapture=nil
                decoded:set("")
                picture:set(nil)
                state:set({})
            end
        end)
    end
    function m.working()
        return progress:get() ~= "" or state:get().busy == true
    end
    function m.locked()
        return m.working() or state:get().pending ~= nil
    end
    function m.running()
        local s=state:get()
        return s.ready and s.session and s.session.status == "running" or false
    end
    function m.has(controller,action)
        local caps = state:get().capabilities or {}
        return caps[controller.."."..action] == true
    end
    function m.capture()
        local s=state:peek()
        if not s.session or s.pending or s.busy then return end
        call("capture",{sandbox=s.sandbox,session_id=s.session.id},"Capturing desktop…")
    end
    function m.send(controller, action, fields, read)
        local s=state:peek()
        if s.pending or s.busy or progress:peek() ~= "" then return end
        local args=table.clone(fields or {})
        args.controller, args.action=controller, action
        if action ~= "create" then args.sandbox=s.sandbox end
        if action ~= "start" and action ~= "create" then
            if not s.session or s.session.status ~= "running" then problem:set("Start a Lite session first.") return end
            args.session_id=s.session.id
        end
        call(if read then "read" else "request",args,if read then "Reading controller state…" else "Preparing review…")
    end
    function m.decide(p, approve)
        local s=state:peek()
        if progress:peek() ~= "" or s.busy or not s.pending or s.pending.id ~= p.id then return end
        if not approve then
            call("decision",{id=p.id,approve=false},"Denying request…")
            return
        end
        if p.expires and os.time() >= p.expires then problem:set("Request expired. Ask for a new action.") m.sync() return end
        progress:set("Running approved action…")
        problem:set("")
        local function finish(r)
            if not r or not r.ok or r.status == "outcome_unknown" or r.status == "failed" then
                problem:set((r and r.error) or "The outcome is unknown. Check the target before retrying.")
            end
            if r and r.ok and r.status == "completed" and p.controller ~= "session" and settings().refresh == "after" then
                recapture=p
            end
            dirty=true
            actionDone()
        end
        local ok=pcall(execute,zeron,p,finish)
        if not ok then finish(nil) end
    end
    service:on("changed",function() m.sync() end)
    zeron.on_setting(function()
        if watching > 0 then m.configure() else configChanged=true end
    end)
    return m
end
