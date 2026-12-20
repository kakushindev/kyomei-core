import Foundation
import SoundcoreKit

let localized = Localizer(module: .module)

extension DeviceState {
    var firmwareLabel: String {
        if let left = firmwareLeft, let right = firmwareRight, left != right {
            return localized("L \(left) · R \(right)")
        }
        return firmware ?? "—"
    }
}

extension AmbientSoundMode {
    var title: String {
        switch self {
        case .noiseCanceling: localized("Noise Cancelling")
        case .transparency: localized("Transparency")
        case .normal: localized("Normal")
        }
    }

    var shortTitle: String {
        switch self {
        case .noiseCanceling: localized("ANC")
        case .transparency: localized("Aware")
        case .normal: localized("Off")
        }
    }

    var symbol: String {
        switch self {
        case .noiseCanceling: "waveform.badge.minus"
        case .transparency: "ear.and.waveform"
        case .normal: "speaker.wave.2"
        }
    }

    var caption: String {
        switch self {
        case .noiseCanceling: localized("Block outside noise")
        case .transparency: localized("Hear your surroundings")
        case .normal: localized("No processing")
        }
    }
}

extension NoiseCancelingMode {
    var title: String {
        switch self {
        case .adaptive: localized("Adaptive")
        case .manual: localized("Manual")
        case .multiScene: localized("Scene")
        case .transportation: localized("Transport")
        case .transport: localized("Transport")
        case .outdoor: localized("Outdoor")
        case .indoor: localized("Indoor")
        case .custom: localized("Custom")
        }
    }

    var symbol: String {
        switch self {
        case .adaptive: "sparkles"
        case .manual: "slider.horizontal.3"
        case .multiScene: "square.grid.2x2"
        case .transportation, .transport: "tram.fill"
        case .outdoor: "tree.fill"
        case .indoor: "house.fill"
        case .custom: "dial.medium"
        }
    }
}

extension TransparencyMode {
    var title: String {
        switch self {
        case .fullyTransparent: localized("Fully Transparent")
        case .vocal: localized("Vocal Mode")
        case .talk: localized("Talk Mode")
        case .manual: localized("Custom")
        }
    }
}

extension MultiSceneMode {
    var title: String {
        switch self {
        case .transport: localized("Transport")
        case .outdoor: localized("Outdoor")
        case .indoor: localized("Indoor")
        }
    }

    var symbol: String {
        switch self {
        case .transport: "tram.fill"
        case .outdoor: "tree.fill"
        case .indoor: "house.fill"
        }
    }
}

extension TransportationMode {
    var title: String {
        switch self {
        case .plane: localized("Plane")
        case .train: localized("Train")
        case .bus: localized("Bus")
        case .car: localized("Car")
        }
    }

    var symbol: String {
        switch self {
        case .plane: "airplane"
        case .train: "tram.fill"
        case .bus: "bus.fill"
        case .car: "car.fill"
        }
    }
}

extension SpatialAudioMode {
    var title: String {
        switch self {
        case .music: localized("Music")
        case .movie: localized("Movie")
        case .gaming: localized("Gaming")
        }
    }

    var symbol: String {
        switch self {
        case .music: "music.note"
        case .movie: "film"
        case .gaming: "gamecontroller"
        }
    }
}

extension PressKind {
    var title: String {
        switch self {
        case .single: localized("Single Tap")
        case .double: localized("Double Tap")
        case .triple: localized("Triple Tap")
        case .long: localized("Press and Hold")
        }
    }

    var symbol: String {
        switch self {
        case .single: "hand.tap"
        case .double: "hand.tap.fill"
        case .triple: "circle.grid.3x3"
        case .long: "hand.point.up.left"
        }
    }
}

extension ButtonAction {
    var title: String {
        switch self {
        case .volumeUp: localized("Volume Up")
        case .volumeDown: localized("Volume Down")
        case .previousSong: localized("Previous Track")
        case .nextSong: localized("Next Track")
        case .ambientSoundMode: localized("Switch Sound Mode")
        case .voiceAssistant: localized("Voice Assistant")
        case .playPause: localized("Play / Pause")
        case .bassUp: "BassUp"
        case .gamingMode: localized("Gaming Mode")
        }
    }
}

extension DecibelRefreshRate {
    var title: String {
        switch self {
        case .realTime: localized("Real Time")
        case .tenSeconds: localized("Every 10 s")
        case .oneMinute: localized("Every Minute")
        }
    }
}

extension DeviceFlag {
    var title: String {
        switch self {
        case .ldac: "LDAC"
        case .touchTone: localized("Touch Tone")
        case .lowBatteryPrompt: localized("Low Battery Prompt")
        case .wearingDetection: localized("Wear Detection")
        case .wearingTone: localized("Wearing Tone")
        case .autoPlayPause: localized("Auto Play / Pause")
        case .gamingMode: localized("Gaming Mode")
        case .touchLock: localized("Touch Lock")
        case .soundLeakCompensation: localized("Sound Leak Compensation")
        case .surroundSound: localized("3D Surround")
        case .voicePrompt: localized("Voice Prompts")
        case .batteryAlert: localized("Battery Alert")
        case .ambientSoundModeVoicePrompt: localized("Sound Mode Voice Prompt")
        }
    }

    var detail: String? {
        switch self {
        case .ldac: localized("High-resolution Bluetooth audio. macOS streams AAC/SBC, so this mostly matters for Android sources.")
        case .wearingDetection: localized("Pause when you take the headphones off.")
        case .autoPlayPause: localized("Resume playback when you put them back on.")
        case .gamingMode: localized("Lower latency for games and video.")
        case .touchLock: localized("Ignore accidental touches.")
        case .soundLeakCompensation: localized("Keeps bass full when the fit is loose.")
        case .surroundSound: localized("Virtual 3D sound stage.")
        default: nil
        }
    }

    var symbol: String {
        switch self {
        case .ldac: "hifispeaker"
        case .touchTone: "hand.tap"
        case .lowBatteryPrompt, .batteryAlert: "battery.25percent"
        case .wearingDetection: "ear"
        case .wearingTone: "bell"
        case .autoPlayPause: "playpause"
        case .gamingMode: "gamecontroller"
        case .touchLock: "lock"
        case .soundLeakCompensation: "drop"
        case .surroundSound: "dot.radiowaves.left.and.right"
        case .voicePrompt, .ambientSoundModeVoicePrompt: "text.bubble"
        }
    }

    /// Settings shown in the Audio group rather than General.
    var isAudio: Bool { [.ldac, .gamingMode, .soundLeakCompensation, .surroundSound].contains(self) }
}

func formatFrequency(_ hz: Int) -> String {
    hz >= 1000 ? (hz % 1000 == 0 ? "\(hz / 1000)k" : String(format: "%.1fk", Double(hz) / 1000)) : "\(hz)"
}

func formatDecibels(_ tenths: Int16) -> String {
    let db = Double(tenths) / 10
    return (db > 0 ? "+" : "") + String(format: "%.1f", db)
}

let equalizerFrequencies = [100, 200, 400, 800, 1600, 3200, 6400, 12800]
