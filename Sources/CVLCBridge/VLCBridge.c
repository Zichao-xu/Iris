#include "VLCBridge.h"

#include <vlc/vlc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <pthread.h>

struct VLCBridge {
    libvlc_instance_t *instance;
    libvlc_media_player_t *player;
    libvlc_media_t *media;
    void *video_view;
    char error[512];
    pthread_mutex_t log_lock;
    char log_errors[1024];
    int saved_spu;
};

// libVLC reports why an input could not be opened (missing AACS library,
// unreadable disc, …) only through its log. Keep the error-level lines of the
// current playback attempt so the UI can explain a failure instead of showing
// a black surface.
static void log_callback(void *data, int level, const libvlc_log_t *ctx, const char *fmt, va_list args) {
    (void)ctx;
    if (level != LIBVLC_ERROR || !data) {
        return;
    }
    VLCBridge *bridge = data;
    char line[256];
    vsnprintf(line, sizeof(line), fmt, args);
    pthread_mutex_lock(&bridge->log_lock);
    size_t used = strlen(bridge->log_errors);
    if (!strstr(bridge->log_errors, line) && used + strlen(line) + 2 < sizeof(bridge->log_errors)) {
        snprintf(bridge->log_errors + used, sizeof(bridge->log_errors) - used, "%s%s", used ? "\n" : "", line);
    }
    pthread_mutex_unlock(&bridge->log_lock);
}

static void set_error(VLCBridge *bridge, const char *fallback) {
    if (!bridge) {
        return;
    }
    const char *vlc_error = libvlc_errmsg();
    snprintf(bridge->error, sizeof(bridge->error), "%s", vlc_error ? vlc_error : fallback);
}

VLCBridge *vlcbridge_create(const char *plugin_path) {
    VLCBridge *bridge = calloc(1, sizeof(VLCBridge));
    if (!bridge) {
        return NULL;
    }
    pthread_mutex_init(&bridge->log_lock, NULL);
    bridge->saved_spu = -1;

    if (plugin_path && plugin_path[0]) {
        setenv("VLC_PLUGIN_PATH", plugin_path, 1);
    }
    const char *arguments[] = {
        "--no-video-title-show",
        "--no-snapshot-preview",
        "--no-osd"
    };

    bridge->instance = libvlc_new(3, arguments);
    if (!bridge->instance) {
        pthread_mutex_destroy(&bridge->log_lock);
        free(bridge);
        return NULL;
    }
    libvlc_log_set(bridge->instance, log_callback, bridge);

    bridge->player = libvlc_media_player_new(bridge->instance);
    if (!bridge->player) {
        set_error(bridge, "Unable to create libVLC media player");
    }
    return bridge;
}

void vlcbridge_destroy(VLCBridge *bridge) {
    if (!bridge) {
        return;
    }
    if (bridge->player) {
        libvlc_media_player_stop(bridge->player);
        libvlc_media_player_release(bridge->player);
    }
    if (bridge->media) {
        libvlc_media_release(bridge->media);
    }
    if (bridge->instance) {
        libvlc_log_unset(bridge->instance);
        libvlc_release(bridge->instance);
    }
    pthread_mutex_destroy(&bridge->log_lock);
    free(bridge);
}

void vlcbridge_set_video_view(VLCBridge *bridge, void *nsview) {
    if (!bridge || !bridge->player) {
        return;
    }
    bridge->video_view = nsview;
    libvlc_media_player_set_nsobject(bridge->player, nsview);
    libvlc_video_set_mouse_input(bridge->player, true);
    libvlc_video_set_key_input(bridge->player, true);
}

int vlcbridge_play_bluray(VLCBridge *bridge, const char *disc_path) {
    if (!bridge || !bridge->instance || !bridge->player || !disc_path) {
        return -1;
    }

    libvlc_media_player_stop(bridge->player);
    bridge->saved_spu = -1;
    if (bridge->media) {
        libvlc_media_release(bridge->media);
        bridge->media = NULL;
    }
    bridge->error[0] = 0;
    pthread_mutex_lock(&bridge->log_lock);
    bridge->log_errors[0] = 0;
    pthread_mutex_unlock(&bridge->log_lock);

    size_t mrl_length = strlen(disc_path) + 16;
    char *mrl = malloc(mrl_length);
    if (!mrl) {
        set_error(bridge, "Unable to allocate Blu-ray location");
        return -1;
    }
    snprintf(mrl, mrl_length, "bluray://%s", disc_path);
    bridge->media = libvlc_media_new_location(bridge->instance, mrl);
    free(mrl);

    if (!bridge->media) {
        set_error(bridge, "Unable to create Blu-ray media");
        return -1;
    }

    libvlc_media_add_option(bridge->media, ":bluray-menu");
    libvlc_media_player_set_media(bridge->player, bridge->media);

    int status = libvlc_media_player_play(bridge->player);
    if (status != 0) {
        set_error(bridge, "Blu-ray playback failed");
    }
    return status;
}

void vlcbridge_stop(VLCBridge *bridge) {
    if (bridge && bridge->player) {
        libvlc_media_player_stop(bridge->player);
    }
}

void vlcbridge_toggle_pause(VLCBridge *bridge) {
    if (bridge && bridge->player) {
        libvlc_media_player_pause(bridge->player);
    }
}

void vlcbridge_navigate(VLCBridge *bridge, VLCBridgeNavigation navigation) {
    if (!bridge || !bridge->player) {
        return;
    }
    libvlc_navigate_mode_t mode = libvlc_navigate_activate;
    switch (navigation) {
        case VLCBridgeNavigateUp: mode = libvlc_navigate_up; break;
        case VLCBridgeNavigateDown: mode = libvlc_navigate_down; break;
        case VLCBridgeNavigateLeft: mode = libvlc_navigate_left; break;
        case VLCBridgeNavigateRight: mode = libvlc_navigate_right; break;
        case VLCBridgeNavigatePopup: mode = libvlc_navigate_popup; break;
        case VLCBridgeNavigateActivate: mode = libvlc_navigate_activate; break;
    }
    libvlc_media_player_navigate(bridge->player, mode);
}

int vlcbridge_player_state(const VLCBridge *bridge) {
    if (!bridge || !bridge->player) {
        return libvlc_Error;
    }
    return (int)libvlc_media_player_get_state(bridge->player);
}

int vlcbridge_has_video_output(const VLCBridge *bridge) {
    if (!bridge || !bridge->player) {
        return 0;
    }
    return libvlc_media_player_has_vout(bridge->player) > 0;
}

int64_t vlcbridge_player_time(const VLCBridge *bridge) {
    if (!bridge || !bridge->player) {
        return -1;
    }
    return libvlc_media_player_get_time(bridge->player);
}

int64_t vlcbridge_player_length(const VLCBridge *bridge) {
    if (!bridge || !bridge->player) {
        return -1;
    }
    return libvlc_media_player_get_length(bridge->player);
}

double vlcbridge_player_frame_rate(const VLCBridge *bridge) {
    if (!bridge || !bridge->media) return 24.0;
    libvlc_media_track_t **tracks = NULL;
    unsigned count = libvlc_media_tracks_get(bridge->media, &tracks);
    double fps = 24.0;
    for (unsigned i=0;i<count;i++) {
        if (tracks[i]->i_type == libvlc_track_video && tracks[i]->video && tracks[i]->video->i_frame_rate_den) {
            double candidate = (double)tracks[i]->video->i_frame_rate_num / tracks[i]->video->i_frame_rate_den;
            if (candidate >= 1 && candidate <= 120) fps = candidate;
            break;
        }
    }
    libvlc_media_tracks_release(tracks, count);
    return fps;
}

int vlcbridge_player_title(const VLCBridge *bridge) {
    return bridge && bridge->player ? libvlc_media_player_get_title(bridge->player) : -1;
}

void vlcbridge_set_player_time(VLCBridge *bridge, int64_t milliseconds) {
    if (bridge && bridge->player) {
        libvlc_media_player_set_time(bridge->player, milliseconds);
    }
}

void vlcbridge_previous_chapter(VLCBridge *bridge) {
    if (bridge && bridge->player) {
        libvlc_media_player_previous_chapter(bridge->player);
    }
}

void vlcbridge_next_chapter(VLCBridge *bridge) {
    if (bridge && bridge->player) {
        libvlc_media_player_next_chapter(bridge->player);
    }
}

int vlcbridge_audio_volume(const VLCBridge *bridge) {
    return bridge && bridge->player ? libvlc_audio_get_volume(bridge->player) : 100;
}

void vlcbridge_set_audio_volume(VLCBridge *bridge, int volume) {
    if (bridge && bridge->player) {
        libvlc_audio_set_volume(bridge->player, volume);
    }
}

int vlcbridge_audio_muted(const VLCBridge *bridge) {
    return bridge && bridge->player ? libvlc_audio_get_mute(bridge->player) : 0;
}

void vlcbridge_toggle_audio_mute(VLCBridge *bridge) {
    if (bridge && bridge->player) {
        libvlc_audio_toggle_mute(bridge->player);
    }
}

// Native disc captions are independent from HDMV menu overlay channels.
// Demux transitions can select a new SPU, so re-check while suppression is on.
void vlcbridge_set_disc_captions_hidden(VLCBridge *bridge, int hidden) {
    if (!bridge || !bridge->player) return;
    if (hidden) {
        int current = libvlc_video_get_spu(bridge->player);
        if (current >= 0) {
            bridge->saved_spu = current;
            libvlc_video_set_spu(bridge->player, -1);
        }
    } else if (bridge->saved_spu >= 0) {
        libvlc_track_description_t *tracks = libvlc_video_get_spu_description(bridge->player);
        for (libvlc_track_description_t *track = tracks; track; track = track->p_next) {
            if (track->i_id == bridge->saved_spu) { libvlc_video_set_spu(bridge->player, track->i_id); break; }
        }
        libvlc_track_description_list_release(tracks);
        bridge->saved_spu = -1;
    }
}

int vlcbridge_subtitle_track_count(const VLCBridge *bridge) {
    if (!bridge || !bridge->player) {
        return -1;
    }
    return libvlc_video_get_spu_count(bridge->player);
}

const char *vlcbridge_last_error(const VLCBridge *bridge) {
    if (!bridge || !bridge->error[0]) {
        return NULL;
    }
    return bridge->error;
}

size_t vlcbridge_copy_log_errors(VLCBridge *bridge, char *buffer, size_t length) {
    if (!bridge || !buffer || length == 0) {
        return 0;
    }
    pthread_mutex_lock(&bridge->log_lock);
    snprintf(buffer, length, "%s", bridge->log_errors);
    pthread_mutex_unlock(&bridge->log_lock);
    return strlen(buffer);
}
