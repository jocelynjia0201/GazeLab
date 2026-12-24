#if SELFTEST
import AVFoundation

@MainActor
func exerciseCameraStartup() {
    // Retain the reply to simulate the interval while the system prompt is up.
    // Neither the actual authorization API nor a capture device is used.
    func check(_ name:String, _ initial:AVAuthorizationStatus,
               reply:(Bool,AVAuthorizationStatus)? = nil, cancelled:Bool = false,
               device:Bool = true, connects:Bool = true, failure:CameraStartup.Failure? = nil) {
        var current = true, state = initial
        var requests = 0, completions = 0, searches = 0, attempts = 0, starts = 0
        var answer:(@MainActor (Bool) -> Void)?
        var error:CameraStartup.Failure?
        CameraStartup.authorizeFollow(status:{state},request:{callback in
            requests += 1
            answer = callback
        },isCurrent:{current}) { result in
            completions += 1
            switch result {
            case .failure(let reason):error = reason
            case .success:
                searches += 1
                let input = CameraStartup.input(device:device ? 1:nil) { id -> Int? in
                    attempts += 1
                    return connects ? id:nil
                }
                switch input {
                case .success:starts += 1
                case .failure(let reason):error = reason
                }
            }
        }
        precondition(requests == (reply == nil ? 0:1))
        if let reply {
            precondition(completions == 0 && searches == 0 && starts == 0)
            current = !cancelled
            state = reply.1
            answer!(reply.0)
        }
        let allowed = !cancelled && (failure == nil || failure == .noDevice || failure == .unavailable)
        precondition(completions == (cancelled ? 0:1) && error == failure)
        precondition(searches == (allowed ? 1:0) && attempts == (allowed && device ? 1:0))
        precondition(starts == (allowed && failure == nil ? 1:0))
        print("PASS camera simulation:",name)
    }
    check("first grant",.notDetermined,reply:(true,.authorized))
    check("first refusal",.notDetermined,reply:(false,.denied),failure:.denied)
    check("previous refusal",.denied,failure:.denied)
    check("restricted",.restricted,failure:.restricted)
    check("already allowed",.authorized)
    check("no built-in camera",.authorized,device:false,failure:.noDevice)
    check("cannot connect",.authorized,connects:false,failure:.unavailable)
    check("cancel while waiting",.notDetermined,reply:(true,.authorized),cancelled:true)
    check("no decision",.notDetermined,reply:(false,.notDetermined),failure:.unconfirmed)
    check("permission revoked",.notDetermined,reply:(true,.denied),failure:.denied)
    check("inconsistent reply",.notDetermined,reply:(false,.authorized),failure:.unconfirmed)
}
#endif
