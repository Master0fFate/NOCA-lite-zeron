-- Only a positive click in the window invokes this function. No tool, event,
-- timer or service method can start the mutating child process.
local Client = require("../lib/client")
local Policy = require("../lib/policy")

return function(zeron, reviewed, done)
    local p=Policy.copy(reviewed)
    local service=zeron.service()
    ui.task(function()
        local ok,answer=pcall(function()
            local claim=service:call("decision",{id=p.id,approve=true,review=p},{timeout=180}):await()
            if not claim.ok then return claim end
            if not Policy.same(claim.review,p) then
                return {ok=false,error="The request changed. Inspect the session again."}
            end
            local client=Client.new(function(args,seconds)
                return zeron.run("noca",args,{timeout=seconds}):await()
            end,ui.json.decode,ui.json.encode)
            local success,r=pcall(Policy.execute,client,p,os.time())
            if not success then
                r={ok=false,code="outcome_unknown",error="The command did not return a result. Inspect the target."}
            end
            return service:call("complete",{id=p.id,result=r},{timeout=20}):await()
        end)
        if ok and type(answer)=="table" then done(answer)
        else done({ok=false,status="outcome_unknown",error="Lost contact with NOCA Lite. Inspect the target before retrying."}) end
    end)
end
