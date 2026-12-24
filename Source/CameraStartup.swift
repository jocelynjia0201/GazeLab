import AVFoundation

enum CameraStartup {
    enum Failure: Error {
        case denied, restricted, unconfirmed, noDevice, unavailable

        var message:String {
            switch self {
            case .denied:return "相机访问已被拒绝。可在「系统设置 → 隐私与安全性 → 摄像头」允许 GazeLab 后重试。"
            case .restricted:return "系统限制了相机访问。请检查屏幕使用时间或设备管理限制。"
            case .unconfirmed:
#if TRACKING_ONLY
                return "未能确认相机权限，请重新开启眼动追踪或点击「校准」。"
#else
                return "未能确认相机权限，未启动定位。请重新点击「开始注视光圈」。"
#endif
            case .noDevice:return "未找到内置摄像头，请打开笔记本屏幕后重试。"
            case .unavailable:return "无法连接内置摄像头，请关闭其他相机应用后重试。"
            }
        }
    }

    // Only the explicit follow-ring button uses this request path.
    @MainActor static func authorizeFollow(
        status:@escaping () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for:.video) },
        request: (@escaping @MainActor (Bool) -> Void) -> Void = { reply in
            AVCaptureDevice.requestAccess(for:.video) { granted in
                DispatchQueue.main.async { reply(granted) }
            }
        },
        isCurrent:@escaping () -> Bool,
        complete:@escaping (Result<Void,Failure>) -> Void
    ) {
        func resolve(_ state:AVAuthorizationStatus, granted:Bool) {
            guard isCurrent() else {return}
            switch state {
            case .authorized where granted:complete(.success(()))
            case .denied:complete(.failure(.denied))
            case .restricted:complete(.failure(.restricted))
            default:complete(.failure(.unconfirmed))
            }
        }
        let state = status()
        if state == .notDetermined {
            request { granted in resolve(status(),granted:granted) }
        } else {
            resolve(state,granted:true)
        }
    }

    // Keep device discovery and input construction on the capture queue.
    static func input<Device,Input>(device:Device?, connect:(Device) -> Input?) -> Result<Input,Failure> {
        guard let device else {return .failure(.noDevice)}
        guard let input = connect(device) else {return .failure(.unavailable)}
        return .success(input)
    }
}
