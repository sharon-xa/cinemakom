// Cinemakom (docs/PLAYER_PERF.md): the video in a Wayland subsurface of its
// own, under Flutter's, each frame presented on the display refresh its
// render thread picks for it (V2), instead of a texture drawn on Flutter's
// 60 Hz clock. The app asks for it (VideoOutputConfiguration.layer) on
// Wayland unless CINEMAKOM_VIDEO_LAYER=0.

#ifndef VIDEO_LAYER_H_
#define VIDEO_LAYER_H_

#include <flutter_linux/flutter_linux.h>
#include <epoxy/egl.h>

#include "mpv/client.h"
#include "mpv/render.h"

typedef struct _VideoLayer VideoLayer;

// Puts a subsurface under |view|'s Flutter content, to present
// |render_context| to from a thread of its own (video_layer_start), with
// |context| (mpv's). Returns NULL where it can't (not Wayland, no wl_subcompositor, no EGL
// surface): then use the texture. It starts hidden.
VideoLayer* video_layer_new(FlView* view,
                            EGLDisplay display,
                            EGLConfig config,
                            EGLContext context,
                            mpv_handle* handle,
                            mpv_render_context* render_context);

// Starts the thread. Only once |context| is current on no thread, its release
// finished (eglMakeCurrent returned): Mesa frees a context for other threads
// before it has let go of it, then takes the window's buffers from whichever
// thread has it by then, and the first draw crashed (docs/PLAYER_PERF.md §6).
void video_layer_start(VideoLayer* self);

// For mpv's update callback: a frame (or a redraw) is due.
void video_layer_wake(VideoLayer* self);

// Shows or hides the video (the player page is on screen, or not). Hidden,
// the surface has no buffer and mpv's frames are taken without drawing, so
// playback goes on; shown again, the current frame is drawn at once.
void video_layer_set_visible(VideoLayer* self, gboolean visible);

// Stops the thread (the context is current nowhere after it) and removes
// the subsurface.
void video_layer_free(VideoLayer* self);

#endif  // VIDEO_LAYER_H_
