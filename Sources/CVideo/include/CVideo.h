#ifndef CVIDEO_H
#define CVIDEO_H
#include <stdbool.h>
#include <stdint.h>

// MARK: Reading a container (FFmpeg). Video packets are handed out as they are; the Mac's hardware decodes them.

typedef struct GFDemuxer GFDemuxer;

typedef struct {
    void *context;
    /// Bytes read, 0 at the end, -1 when the source failed, -2 when it was interrupted on purpose.
    int (*read)(void *context, uint8_t *buffer, int size);
    /// Moves the read position. -1 if that isn't possible.
    int64_t (*seek)(void *context, int64_t offset);
    /// Total bytes, or -1 if unknown.
    int64_t (*size)(void *context);
} GFSource;

enum {
    GF_OK = 0,
    GF_EOF = -1,
    GF_ERROR_SOURCE = -2,   // reading failed (network): worth retrying
    GF_ERROR_FORMAT = -3,   // not something we can read
    GF_AGAIN = -4,
    GF_INTERRUPTED = -5,
};

enum { GF_VIDEO = 0, GF_AUDIO = 1, GF_SUBTITLE = 2, GF_OTHER = 3 };

typedef struct {
    int index, type;
    char codec[32];
    char language[16];
    char title[200];
    int isDefault, isForced, isHearingImpaired, isAttachedPicture, isBitmap;
    // Video
    int width, height, bitDepth;
    double fps;
    int profile, level;
    int primaries, transfer, matrix, fullRange;
    int hasDovi, doviProfile, doviLevel, doviRpu, doviEl, doviBl, doviCompatibility;
    int hasMastering; double display[8]; double minLuminance, maxLuminance;
    int hasLightLevel, maxCLL, maxFALL;
    double sampleAspect;
    /// How far it has to be turned to stand upright, clockwise: 0, 90, 180 or 270 (a phone held upright films on its side and says so).
    int rotation;
    /// Two half pictures in each, as in television: shown as it is, everything that moves has combs.
    int isInterlaced;
    // Audio
    int channels, sampleRate;
    int64_t bitrate;
    const uint8_t *extradata;
    int extradataSize;
} GFStream;

typedef struct {
    int stream;
    /// Seconds. NAN when the container doesn't say.
    double pts, dts, duration;
    int keyframe;
    const uint8_t *data;
    int size;
    /// Byte position in the file, -1 if unknown.
    int64_t position;
    /// New codec setup inside the stream (resolution change), or NULL.
    const uint8_t *newExtradata;
    int newExtradataSize;
} GFPacket;

/// `hint` is a file name such as "film.mkv"; it only helps to recognise the format.
GFDemuxer *gf_open(GFSource source, const char *hint, int *error);
int gf_stream_count(const GFDemuxer *d);
void gf_stream(const GFDemuxer *d, int index, GFStream *out);
double gf_duration(const GFDemuxer *d);
double gf_start_time(const GFDemuxer *d);
int64_t gf_bitrate(const GFDemuxer *d);
const char *gf_format(const GFDemuxer *d);
/// Streams that are off aren't read at all.
void gf_enable(GFDemuxer *d, int stream, bool on);
/// The next packet of a stream that's on. Its data stays valid until the next call.
int gf_read(GFDemuxer *d, GFPacket *out);
/// How long it really is, if somebody else knows. Television recordings may have clocks that start over in the middle: then the file's own
/// idea of its length is wrong, and places in it are found by their share of the bytes.
void gf_expect(GFDemuxer *d, double seconds);
/// To the keyframe at or before `seconds`.
bool gf_seek(GFDemuxer *d, double seconds);
/// Chapters: count, then start/end/title for each.
int gf_chapter_count(const GFDemuxer *d);
void gf_chapter(const GFDemuxer *d, int index, double *start, double *end, char *title, int titleSize);
void gf_close(GFDemuxer *d);

// MARK: Packing a downloaded conversion into one file

/// A stretch of a conversion in a file of its own, and where in the film it begins.
typedef struct { const char *path; double offset; } GFStretch;
/// One picture track and one sound track, without decoding anything, as a Matroska file. GF_OK, or an error.
/// `seconds` gets the length. `cancel` is looked at now and then: nonzero stops it.
int gf_join(const GFStretch *stretches, int count, const char *output, const char *language, double *seconds, const int *cancel);

// MARK: Audio: any codec in, 32-bit float interleaved at a fixed rate and channel count out.

typedef struct GFAudio GFAudio;
/// `channels` 2, 6 or 8. `dialogue` lifts the centre channel when mixing down (1 = as is).
GFAudio *gf_audio_open(const GFDemuxer *d, int stream, int channels, int rate, double dialogue);
int gf_audio_send(GFAudio *a, const GFPacket *packet);
/// GF_OK with `frames` frames in `data` (valid until the next call), GF_AGAIN when it wants more, or an error.
int gf_audio_receive(GFAudio *a, const float **data, int *frames, double *pts);
void gf_audio_flush(GFAudio *a);
void gf_audio_close(GFAudio *a);
const char *gf_audio_layout(const GFAudio *a);

// MARK: Video the hardware doesn't decode, and interlaced video, which it doesn't make whole

typedef struct GFVideo GFVideo;
typedef struct {
    double pts, duration;   // seconds; duration 0 when unknown
    int width, height;
    /// Bits per sample, and by how many powers of two the colour is smaller, each way.
    int bits, chromaX, chromaY;
    int primaries, transfer, matrix, fullRange;
    double sampleAspect;
    const void *frame;
} GFPicture;
/// `fields`: interlaced pictures become twice as many whole ones.
GFVideo *gf_video_open(const GFDemuxer *d, int stream, bool fields);
/// Whether there's a decoder for it at all.
bool gf_video_can(const char *codec);
/// `data` NULL: nothing more comes, hand out what's left.
int gf_video_send(GFVideo *v, const uint8_t *data, int size, double pts, double dts, double duration);
/// GF_OK with a picture (valid until the next call), GF_AGAIN when it wants more, GF_EOF at the end.
int gf_video_receive(GFVideo *v, GFPicture *out);
/// Into a picture of two planes: brightness, then both colours side by side. Above eight bits: sixteen, filled from the top.
/// `chromaX`, `chromaY`: how the target's colour is made smaller.
void gf_video_copy(const GFPicture *p, uint8_t *luma, int lumaStride, uint8_t *chroma, int chromaStride, int chromaX, int chromaY);
void gf_video_flush(GFVideo *v);
void gf_video_close(GFVideo *v);

// MARK: Subtitles: text (as ASS events or plain) and pictures (PGS, VobSub, DVB) as RGBA.

typedef struct GFSubtitles GFSubtitles;
typedef struct {
    double start, end;      // seconds; end NAN when it lasts until the next one
    int count;              // rects; 0 means "clear the screen"
} GFSubtitle;
typedef struct {
    int isBitmap;
    const char *text;       // ASS event or plain text
    int x, y, width, height;
    const uint8_t *rgba;
    int canvasWidth, canvasHeight;
} GFSubtitleRect;

GFSubtitles *gf_subtitles_open(const GFDemuxer *d, int stream);
/// Without a file around it: by the name of its kind, and what a file would say about it beside it.
GFSubtitles *gf_subtitles_open_alone(const char *codec, const uint8_t *extradata, int extradataSize);
/// 1 when a subtitle came out, 0 when not, negative on errors.
int gf_subtitles_decode(GFSubtitles *s, const GFPacket *packet, GFSubtitle *out);
void gf_subtitles_rect(GFSubtitles *s, int index, GFSubtitleRect *out);
/// The ASS header (styles), if the stream has one.
const char *gf_subtitles_header(const GFSubtitles *s);
void gf_subtitles_close(GFSubtitles *s);

#endif
