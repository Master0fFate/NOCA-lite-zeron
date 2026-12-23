local zeron = require("./zeron")("noca-lite")
local Client = require("./lib/client")
local Runtime = require("./lib/runtime")

local preferences = zeron.store("preferences", {})
local client = Client.new(function(args, timeout)
    return zeron.run("noca", args, { timeout = timeout }):await()
end, zeron.json.decode, zeron.json.encode)

local function defer(seconds, fn)
    zeron.task(function()
        zeron.sleep(math.max(0.1, seconds)):await()
        fn()
    end)
end

-- Pass no file name or program options. The helper owns a private temporary
-- directory and can only publish a validated PNG or remove its own old files.
local function publish(encoded)
    local ok, r = pcall(function()
        return zeron.run("noca-lite-image", {}, { stdin = encoded, timeout = 8 }):await()
    end)
    if not ok or r.status ~= 0 or type(r.stdout)~="string" then return nil end
    local path = r.stdout:match("^(/[^%c]+/noca%-lite%-%d+/[a-f0-9]+%.png)%s*$")
    if not path or #path > 2048 then return nil end
    defer(92, function()
        pcall(function() zeron.run("noca-lite-image", {"--expire"}, {timeout=5}):await() end)
    end)
    return path
end

local app = Runtime.new(client,{
    now=os.time, spawn=zeron.task, wait=function(n) zeron.sleep(n):await() end, defer=defer,
    load=function() return preferences:get() end, save=function(p) preferences:set(p) end,
    emit=function() zeron.emit("changed", { at = os.time() }) end, publish=publish,
})

local function localCall(call)
    return type(call)=="table" and type(call.from)=="table" and not call.from.unverified and call.from.id==zeron.device.id
end

for _,method in ipairs({"configure","select","snapshot","refresh","image","capture","read","request","decision","complete"}) do
    zeron.serve(method, function(args,call)
        if not localCall(call) or call.kind~="call" then return {ok=false,error="Use the local Zeron window."} end
        return app.window(method,args)
    end, {safe=method=="snapshot" or method=="image"})
end

-- Deliberately disjoint from the window methods. Tools cannot claim, decide,
-- supply execution results or change the configured sandbox.
for _,name in ipairs({
    "noca_discover","noca_session_status","noca_session_start","noca_session_end",
    "noca_desktop_view","noca_desktop_action","noca_browser_state","noca_browser_action",
    "noca_terminal_read","noca_terminal_execute","noca_action_status",
}) do
    zeron.tool {name=name, run=function(args,call)
        if not localCall(call) or call.kind~="tool" then return {ok=false,error="Use the local service."} end
        return app.tool(name,args,call.chat or "@local")
    end}
end
