package sdl3

// SDL itself is in dui's libdui; these are what it needs from the system. On Linux SDL loads X11,
// Wayland and Vulkan when it runs.
when ODIN_OS == .Darwin {
	@(export)
	foreign import lib {"system:AudioToolbox.framework", "system:AVFoundation.framework", "system:Carbon.framework", "system:Cocoa.framework", "system:CoreAudio.framework", "system:CoreHaptics.framework", "system:CoreMedia.framework", "system:CoreVideo.framework", "system:ForceFeedback.framework", "system:Foundation.framework", "system:GameController.framework", "system:IOKit.framework", "system:Metal.framework", "system:QuartzCore.framework", "system:UniformTypeIdentifiers.framework"}
} else {
	@(export)
	foreign import lib {"system:m", "system:dl", "system:pthread"}
}
