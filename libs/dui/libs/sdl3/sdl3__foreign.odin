package sdl3

// SDL itself is in dui's libdui; these are what it needs from the system. On Linux SDL loads X11,
// Wayland and Vulkan when it runs, and on Windows Direct3D and Vulkan.
when ODIN_OS == .Darwin {
	@(export)
	foreign import lib {"system:AudioToolbox.framework", "system:AVFoundation.framework", "system:Carbon.framework", "system:Cocoa.framework", "system:CoreAudio.framework", "system:CoreHaptics.framework", "system:CoreMedia.framework", "system:CoreVideo.framework", "system:ForceFeedback.framework", "system:Foundation.framework", "system:GameController.framework", "system:IOKit.framework", "system:Metal.framework", "system:QuartzCore.framework", "system:UniformTypeIdentifiers.framework"}
} else when ODIN_OS == .Windows {
	@(export)
	foreign import lib {"system:kernel32.lib", "system:user32.lib", "system:gdi32.lib", "system:winmm.lib", "system:imm32.lib", "system:ole32.lib", "system:oleaut32.lib", "system:version.lib", "system:uuid.lib", "system:advapi32.lib", "system:setupapi.lib", "system:shell32.lib", "system:dinput8.lib"}
} else {
	@(export)
	foreign import lib {"system:m", "system:dl", "system:pthread"}
}
