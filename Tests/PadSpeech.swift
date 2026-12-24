import AVFoundation

guard CommandLine.arguments.count == 3 else {exit(64)}
do {
    let input = try AVAudioFile(forReading:URL(fileURLWithPath:CommandLine.arguments[1]))
    let format = input.processingFormat
    guard input.length > 0, input.length < 500000, format.channelCount == 1,
          let buf = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(input.length)),
          let pad = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(format.sampleRate)),
          let samples = pad.floatChannelData else {print("Invalid or missing fixture audio");exit(77)}
    try input.read(into:buf)
    let out = try AVAudioFile(forWriting:URL(fileURLWithPath:CommandLine.arguments[2]),settings:format.settings)
    pad.frameLength = pad.frameCapacity
    memset(samples[0],0,Int(pad.frameLength)*4)
    for part in [pad,buf,pad,pad] {try out.write(from:part)}
    print("Test waveform frames",buf.frameLength)
} catch {print("Fixture audio unavailable",error);exit(77)}
