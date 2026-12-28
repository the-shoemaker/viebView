#include "CVideo.h"
#include <math.h>
#include <string.h>
#include <libavcodec/avcodec.h>
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/display.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/mastering_display_metadata.h>
#include <libavutil/opt.h>
#include <libavutil/pixdesc.h>
#include <libswresample/swresample.h>

struct GFDemuxer {
    GFSource source;
    int64_t position;
    bool sourceFailed, interrupted;
    AVFormatContext *format;
    AVIOContext *io;
    AVPacket *packet;
    int badReads;
    // Clocks that start over
    bool restarts;           // a format where they may
    bool loose;              // this one's do: places are found by bytes
    double expected;         // the real length, 0 if unknown
    double shift, oldShift;  // added to its times, now and before the last restart
    double *last;            // per stream, where its next packet belongs
    bool landing;            // the next packet tells where a jump by bytes ended up
    double target;
};

static int read_packet(void *opaque, uint8_t *buffer, int size) {
    GFDemuxer *d = opaque;
    int n = d->source.read(d->source.context, buffer, size);
    if (n == -2) { d->interrupted = true; return AVERROR_EXIT; }
    if (n < 0) { d->sourceFailed = true; return AVERROR(EIO); }
    if (n == 0) return AVERROR_EOF;
    d->position += n;
    return n;
}

static int64_t seek_source(void *opaque, int64_t offset, int whence) {
    GFDemuxer *d = opaque;
    int64_t size = d->source.size(d->source.context);
    if (whence & AVSEEK_SIZE) return size;
    switch (whence & ~AVSEEK_FORCE) {
    case SEEK_CUR: offset += d->position; break;
    case SEEK_END: if (size < 0) return -1; offset += size; break;
    }
    if (offset < 0 || d->source.seek(d->source.context, offset) < 0) return -1;
    d->position = offset;
    return offset;
}

GFDemuxer *gf_open(GFSource source, const char *hint, int *error) {
    av_log_set_level(AV_LOG_QUIET);
    GFDemuxer *d = av_mallocz(sizeof(GFDemuxer));
    d->source = source;
    *error = GF_ERROR_FORMAT;
    const int bufferSize = 256 * 1024;
    d->io = avio_alloc_context(av_malloc(bufferSize), bufferSize, 0, d, read_packet, NULL, seek_source);
    d->io->seekable = source.size(source.context) >= 0 ? AVIO_SEEKABLE_NORMAL : 0;
    d->format = avformat_alloc_context();
    d->format->pb = d->io;
    d->format->flags |= AVFMT_FLAG_CUSTOM_IO | AVFMT_FLAG_DISCARD_CORRUPT | AVFMT_FLAG_GENPTS;
    d->format->probesize = 4 * 1024 * 1024;
    d->format->max_analyze_duration = 2 * AV_TIME_BASE;
    d->format->fps_probe_size = 0;

    AVDictionary *options = NULL;
    // Matroska files on servers are often huge; the index at the end is worth one jump.
    if (avformat_open_input(&d->format, hint, NULL, &options) < 0) { av_dict_free(&options); goto fail; }
    av_dict_free(&options);
    if (avformat_find_stream_info(d->format, NULL) < 0) goto fail;
    d->packet = av_packet_alloc();
    d->restarts = (d->format->iformat->flags & AVFMT_TS_DISCONT) != 0;
    d->last = av_malloc_array(d->format->nb_streams + 64, sizeof(double));
    for (unsigned i = 0; i < d->format->nb_streams + 64; i++) d->last[i] = NAN;
    *error = GF_OK;
    return d;
fail:
    if (d->sourceFailed) *error = GF_ERROR_SOURCE;
    if (d->interrupted) *error = GF_INTERRUPTED;
    gf_close(d);
    return NULL;
}

int gf_stream_count(const GFDemuxer *d) { return (int)d->format->nb_streams; }

static void copy(char *to, const char *from, size_t size) {
    if (!from) { to[0] = 0; return; }
    strncpy(to, from, size - 1);
    to[size - 1] = 0;
}

void gf_stream(const GFDemuxer *d, int index, GFStream *out) {
    memset(out, 0, sizeof(GFStream));
    const AVStream *s = d->format->streams[index];
    const AVCodecParameters *p = s->codecpar;
    out->index = index;
    switch (p->codec_type) {
    case AVMEDIA_TYPE_VIDEO: out->type = GF_VIDEO; break;
    case AVMEDIA_TYPE_AUDIO: out->type = GF_AUDIO; break;
    case AVMEDIA_TYPE_SUBTITLE: out->type = GF_SUBTITLE; break;
    default: out->type = GF_OTHER;
    }
    copy(out->codec, avcodec_get_name(p->codec_id), sizeof(out->codec));
    const AVDictionaryEntry *lang = av_dict_get(s->metadata, "language", NULL, 0);
    copy(out->language, lang ? lang->value : "", sizeof(out->language));
    const AVDictionaryEntry *title = av_dict_get(s->metadata, "title", NULL, 0);
    copy(out->title, title ? title->value : "", sizeof(out->title));
    out->isDefault = (s->disposition & AV_DISPOSITION_DEFAULT) != 0;
    out->isForced = (s->disposition & AV_DISPOSITION_FORCED) != 0;
    out->isHearingImpaired = (s->disposition & AV_DISPOSITION_HEARING_IMPAIRED) != 0;
    out->isAttachedPicture = (s->disposition & AV_DISPOSITION_ATTACHED_PIC) != 0;
    const AVCodecDescriptor *desc = avcodec_descriptor_get(p->codec_id);
    out->isBitmap = desc && (desc->props & AV_CODEC_PROP_BITMAP_SUB);
    out->width = p->width; out->height = p->height;
    const AVPixFmtDescriptor *pix = av_pix_fmt_desc_get(p->format);
    out->bitDepth = pix ? pix->comp[0].depth : (p->bits_per_raw_sample ? p->bits_per_raw_sample : 8);
    AVRational rate = s->avg_frame_rate.num ? s->avg_frame_rate : s->r_frame_rate;
    out->fps = rate.den ? av_q2d(rate) : 0;
    /* A transport stream reports its 90 kHz clock as the rate: the codec's own then, or nothing. */
    if (out->fps > 240) out->fps = (p->framerate.num && p->framerate.den && av_q2d(p->framerate) <= 240) ? av_q2d(p->framerate) : 0;
    out->profile = p->profile; out->level = p->level;
    out->primaries = p->color_primaries; out->transfer = p->color_trc; out->matrix = p->color_space;
    out->fullRange = p->color_range == AVCOL_RANGE_JPEG;
    AVRational sar = p->codec_type == AVMEDIA_TYPE_VIDEO ? av_guess_sample_aspect_ratio(d->format, (AVStream *)s, NULL) : (AVRational){ 1, 1 };
    out->sampleAspect = sar.num > 0 && sar.den > 0 ? av_q2d(sar) : 1;
    // Nonsense in the file (seen from old encoders) isn't believed.
    if (out->sampleAspect < 0.2 || out->sampleAspect > 5) out->sampleAspect = 1;
    out->isInterlaced = p->field_order > AV_FIELD_PROGRESSIVE;
    out->channels = p->ch_layout.nb_channels;
    out->sampleRate = p->sample_rate;
    out->bitrate = p->bit_rate;
    out->extradata = p->extradata;
    out->extradataSize = p->extradata_size;

    const AVPacketSideData *side;
    if ((side = av_packet_side_data_get(p->coded_side_data, p->nb_coded_side_data, AV_PKT_DATA_DISPLAYMATRIX)) && side->size >= 9 * sizeof(int32_t)) {
        double turn = -av_display_rotation_get((const int32_t *)side->data);
        if (!isnan(turn)) out->rotation = ((int)lround(turn / 90) * 90 % 360 + 360) % 360;
    }
    if ((side = av_packet_side_data_get(p->coded_side_data, p->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF))) {
        const AVDOVIDecoderConfigurationRecord *dovi = (const void *)side->data;
        out->hasDovi = 1;
        out->doviProfile = dovi->dv_profile; out->doviLevel = dovi->dv_level;
        out->doviRpu = dovi->rpu_present_flag; out->doviEl = dovi->el_present_flag; out->doviBl = dovi->bl_present_flag;
        out->doviCompatibility = dovi->dv_bl_signal_compatibility_id;
    }
    if ((side = av_packet_side_data_get(p->coded_side_data, p->nb_coded_side_data, AV_PKT_DATA_MASTERING_DISPLAY_METADATA))) {
        const AVMasteringDisplayMetadata *m = (const void *)side->data;
        if (m->has_primaries) {
            out->hasMastering = 1;
            for (int i = 0; i < 3; i++) { out->display[i * 2] = av_q2d(m->display_primaries[i][0]); out->display[i * 2 + 1] = av_q2d(m->display_primaries[i][1]); }
            out->display[6] = av_q2d(m->white_point[0]); out->display[7] = av_q2d(m->white_point[1]);
        }
        if (m->has_luminance) { out->minLuminance = av_q2d(m->min_luminance); out->maxLuminance = av_q2d(m->max_luminance); }
    }
    if ((side = av_packet_side_data_get(p->coded_side_data, p->nb_coded_side_data, AV_PKT_DATA_CONTENT_LIGHT_LEVEL))) {
        const AVContentLightMetadata *l = (const void *)side->data;
        out->hasLightLevel = 1; out->maxCLL = l->MaxCLL; out->maxFALL = l->MaxFALL;
    }
}

double gf_duration(const GFDemuxer *d) { return d->format->duration != AV_NOPTS_VALUE ? (double)d->format->duration / AV_TIME_BASE : 0; }
double gf_start_time(const GFDemuxer *d) { return d->format->start_time != AV_NOPTS_VALUE ? (double)d->format->start_time / AV_TIME_BASE : 0; }
int64_t gf_bitrate(const GFDemuxer *d) { return d->format->bit_rate; }
const char *gf_format(const GFDemuxer *d) { return d->format->iformat->name; }

void gf_enable(GFDemuxer *d, int stream, bool on) {
    if (stream >= 0 && stream < (int)d->format->nb_streams) d->format->streams[stream]->discard = on ? AVDISCARD_DEFAULT : AVDISCARD_ALL;
}

static double seconds(int64_t t, AVRational base) { return t == AV_NOPTS_VALUE ? NAN : t * av_q2d(base); }

/// Puts a packet's times on one clock that never starts over, whatever the file's does, and fills in missing ones.
static void settle(GFDemuxer *d, const AVStream *s, GFPacket *out) {
    if (out->stream >= (int)d->format->nb_streams || s->codecpar->codec_type == AVMEDIA_TYPE_SUBTITLE || s->codecpar->codec_type == AVMEDIA_TYPE_DATA) {
        out->pts += d->shift; out->dts += d->shift;
        return;
    }
    double *last = &d->last[out->stream < 64 ? out->stream : 63];
    double t = isnan(out->dts) ? out->pts : out->dts;
    if (isnan(t)) {
        // No time at all: right after the one before.
        if (!isnan(*last)) { out->pts = out->dts = *last; *last += out->duration > 0 ? out->duration : 0.04; }
        return;
    }
    if (d->restarts) {
        double shift = d->shift;
        if (d->landing) {
            d->shift = d->oldShift = shift = d->target - t;
            d->landing = false;
        } else if (!isnan(*last) && (t + shift < *last - 1 || t + shift > *last + 10)) {
            if (t + d->oldShift > *last - 1 && t + d->oldShift < *last + 10) shift = d->oldShift;   // a straggler from before the restart
            else {
                double front = *last;
                for (int i = 0; i < 64; i++) if (d->last[i] > front && d->last[i] < front + 5) front = d->last[i];
                d->oldShift = d->shift;
                d->shift = shift = front - t;
                d->loose = true;
            }
        }
        out->pts += shift; out->dts += shift; t += shift;
    }
    *last = t + out->duration;
}

void gf_expect(GFDemuxer *d, double seconds) {
    d->expected = seconds;
    double own = gf_duration(d);
    if (d->restarts && seconds > 0 && fabs(own - seconds) > fmax(20, seconds * 0.06)) d->loose = true;
}

int gf_read(GFDemuxer *d, GFPacket *out) {
    for (;;) {
        av_packet_unref(d->packet);
        int r = av_read_frame(d->format, d->packet);
        if (d->interrupted) { d->interrupted = false; return GF_INTERRUPTED; }
        if (d->sourceFailed) return GF_ERROR_SOURCE;
        if (r == AVERROR_EOF) return GF_EOF;
        if (r < 0) {
            // Damaged container data: try to read past it.
            if (++d->badReads > 400 || avio_feof(d->io)) return GF_EOF;
            continue;
        }
        d->badReads = 0;
        const AVStream *s = d->format->streams[d->packet->stream_index];
        if (s->discard == AVDISCARD_ALL) continue;
        out->stream = d->packet->stream_index;
        out->pts = seconds(d->packet->pts, s->time_base);
        out->dts = seconds(d->packet->dts, s->time_base);
        out->duration = d->packet->duration > 0 ? d->packet->duration * av_q2d(s->time_base) : 0;
        out->keyframe = (d->packet->flags & AV_PKT_FLAG_KEY) != 0;
        out->data = d->packet->data;
        out->size = d->packet->size;
        out->position = d->packet->pos;
        size_t size = 0;
        out->newExtradata = av_packet_get_side_data(d->packet, AV_PKT_DATA_NEW_EXTRADATA, &size);
        out->newExtradataSize = (int)size;
        settle(d, s, out);
        return GF_OK;
    }
}

/// A recording has no index: a jump lands on some packet near the place, and the picture only began with the next whole one,
/// up to ten seconds later. So the whole picture before the place is looked for, further and further back.
static int seek_whole(GFDemuxer *d, int video, int64_t ts) {
    AVStream *s = d->format->streams[video];
    double unit = av_q2d(s->time_base);
    int64_t first = s->start_time != AV_NOPTS_VALUE ? s->start_time : INT64_MIN;
    const double back[] = { 1, 3, 7, 16 };
    for (int i = 0; i < 4; i++) {
        int64_t from = ts - (int64_t)(back[i] / unit), found = -1;
        bool atStart = first != INT64_MIN && from <= first;
        int r = av_seek_frame(d->format, video, atStart ? first : from, AVSEEK_FLAG_BACKWARD);
        if (r < 0) return r;
        for (int n = 0; n < 60000 && !d->interrupted; n++) {
            if (av_read_frame(d->format, d->packet) < 0) break;
            AVPacket *p = d->packet;
            int64_t at = p->pts != AV_NOPTS_VALUE ? p->pts : p->dts;
            bool past = false;
            if (p->stream_index == video && at != AV_NOPTS_VALUE) {
                past = at > ts;
                if (!past && (p->flags & AV_PKT_FLAG_KEY) && p->pos >= 0) found = p->pos;
            }
            av_packet_unref(p);
            if (past) break;
        }
        if (d->interrupted) return -1;
        if (found >= 0) return av_seek_frame(d->format, -1, found, AVSEEK_FLAG_BYTE);
        if (atStart) break;
    }
    d->io->eof_reached = 0;
    return av_seek_frame(d->format, video, ts, AVSEEK_FLAG_BACKWARD);
}

bool gf_seek(GFDemuxer *d, double target) {
    d->sourceFailed = false;
    d->interrupted = false;
    d->io->error = 0;
    d->io->eof_reached = 0;
    int video = av_find_best_stream(d->format, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    double start = gf_start_time(d);
    int r;
    for (int i = 0; i < 64; i++) d->last[i] = NAN;
    d->landing = false;
    int64_t size = d->source.size(d->source.context);
    if (d->loose && size > 0 && target < 1) {
        d->shift = d->oldShift = 0;
        r = av_seek_frame(d->format, -1, 0, AVSEEK_FLAG_BYTE);
    } else if (d->loose && size > 0 && fmax(d->expected, gf_duration(d)) > 0) {
        double share = fmin(target / fmax(d->expected, gf_duration(d)), 0.999);
        d->target = target + start;
        d->landing = true;
        r = av_seek_frame(d->format, -1, (int64_t)(size * share), AVSEEK_FLAG_BYTE);
    } else if (video >= 0) {
        AVStream *s = d->format->streams[video];
        int64_t ts = (int64_t)((target + start) / av_q2d(s->time_base));
        bool recording = size > 0 && target > 0.5 && strstr(d->format->iformat->name, "mpegts");
        r = recording ? seek_whole(d, video, ts) : av_seek_frame(d->format, video, ts, AVSEEK_FLAG_BACKWARD);
        if (r < 0) r = avformat_seek_file(d->format, video, INT64_MIN, ts, ts, 0);
    } else {
        int64_t ts = (int64_t)((target + start) * AV_TIME_BASE);
        r = avformat_seek_file(d->format, -1, INT64_MIN, ts, ts, 0);
    }
    if (r < 0 && target < 0.01) r = av_seek_frame(d->format, -1, 0, AVSEEK_FLAG_BYTE);
    d->badReads = 0;
    return r >= 0;
}

int gf_chapter_count(const GFDemuxer *d) { return (int)d->format->nb_chapters; }
void gf_chapter(const GFDemuxer *d, int index, double *start, double *end, char *title, int titleSize) {
    const AVChapter *c = d->format->chapters[index];
    *start = c->start * av_q2d(c->time_base) - gf_start_time(d);
    *end = c->end * av_q2d(c->time_base) - gf_start_time(d);
    const AVDictionaryEntry *t = av_dict_get(c->metadata, "title", NULL, 0);
    copy(title, t ? t->value : "", titleSize);
}

void gf_close(GFDemuxer *d) {
    if (!d) return;
    av_packet_free(&d->packet);
    av_freep(&d->last);
    avformat_close_input(&d->format);
    if (d->io) { av_freep(&d->io->buffer); avio_context_free(&d->io); }
    av_free(d);
}

// MARK: Packing

int gf_join(const GFStretch *stretches, int count, const char *output, const char *language, double *seconds, const int *cancel) {
    av_log_set_level(AV_LOG_QUIET);
    AVFormatContext *out = NULL;
    AVPacket *packet = av_packet_alloc();
    int result = GF_ERROR_FORMAT;
    int target[2] = { -1, -1 };                          // picture, sound
    int64_t last[2] = { AV_NOPTS_VALUE, AV_NOPTS_VALUE };
    double end = 0;
    bool begun = false;
    if (avformat_alloc_output_context2(&out, NULL, "matroska", output) < 0) goto done;

    for (int i = 0; i < count; i++) {
        AVFormatContext *in = NULL;
        // A stretch broken off before anything useful came isn't the end of it all.
        if (avformat_open_input(&in, stretches[i].path, NULL, NULL) < 0) continue;
        if (avformat_find_stream_info(in, NULL) < 0) { avformat_close_input(&in); continue; }
        int source[2] = { av_find_best_stream(in, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0), av_find_best_stream(in, AVMEDIA_TYPE_AUDIO, -1, -1, NULL, 0) };
        if (source[0] < 0) { avformat_close_input(&in); continue; }
        if (!begun) {
            for (int k = 0; k < 2; k++) {
                if (source[k] < 0) continue;
                AVStream *s = avformat_new_stream(out, NULL);
                if (!s || avcodec_parameters_copy(s->codecpar, in->streams[source[k]]->codecpar) < 0) { avformat_close_input(&in); goto done; }
                s->codecpar->codec_tag = 0;
                s->time_base = (AVRational){ 1, 1000 };
                s->avg_frame_rate = in->streams[source[k]]->avg_frame_rate;
                if (k == 1 && language && language[0]) av_dict_set(&s->metadata, "language", language, 0);
                target[k] = s->index;
            }
            if (avio_open(&out->pb, output, AVIO_FLAG_WRITE) < 0 || avformat_write_header(out, NULL) < 0) { avformat_close_input(&in); result = GF_ERROR_SOURCE; goto done; }
            begun = true;
        }
        double start = in->start_time != AV_NOPTS_VALUE ? (double)in->start_time / AV_TIME_BASE : 0;
        double until = i + 1 < count ? stretches[i + 1].offset : INFINITY;
        while (av_read_frame(in, packet) >= 0) {
            if (cancel && *cancel) { result = GF_INTERRUPTED; av_packet_unref(packet); avformat_close_input(&in); goto done; }
            int k = packet->stream_index == source[0] ? 0 : packet->stream_index == source[1] ? 1 : -1;
            if (k < 0 || target[k] < 0) { av_packet_unref(packet); continue; }
            AVRational base = in->streams[packet->stream_index]->time_base;
            int64_t any = packet->pts != AV_NOPTS_VALUE ? packet->pts : packet->dts;
            if (any == AV_NOPTS_VALUE) { av_packet_unref(packet); continue; }
            double at = any * av_q2d(base) - start + stretches[i].offset;
            // The next stretch has it too.
            if (at >= until - 0.0005) { av_packet_unref(packet); continue; }
            AVStream *to = out->streams[target[k]];
            int64_t shift = llround((stretches[i].offset - start) / av_q2d(base));
            if (packet->pts == AV_NOPTS_VALUE) packet->pts = packet->dts;
            if (packet->dts == AV_NOPTS_VALUE) packet->dts = packet->pts;
            packet->pts += shift; packet->dts += shift;
            av_packet_rescale_ts(packet, base, to->time_base);
            // Matroska keeps milliseconds: two at the same one, or a step back where stretches meet, are nudged along.
            if (last[k] != AV_NOPTS_VALUE && packet->dts <= last[k]) packet->dts = last[k] + 1;
            if (packet->pts < packet->dts) packet->pts = packet->dts;
            last[k] = packet->dts;
            packet->stream_index = target[k];
            packet->pos = -1;
            if (at > end) end = at;
            if (av_interleaved_write_frame(out, packet) < 0) { result = GF_ERROR_SOURCE; avformat_close_input(&in); goto done; }
        }
        avformat_close_input(&in);
    }
    if (begun) result = av_write_trailer(out) < 0 || (out->pb && out->pb->error < 0) ? GF_ERROR_SOURCE : GF_OK;
done:
    if (seconds) *seconds = end;
    av_packet_free(&packet);
    if (out) { if (out->pb) avio_closep(&out->pb); avformat_free_context(out); }
    return result;
}

// MARK: Audio

struct GFAudio {
    AVCodecContext *codec;
    AVPacket *packet;
    AVFrame *frame;
    SwrContext *swr;
    AVRational base;
    int channels, rate;
    double dialogue;
    int swrRate, swrFormat;
    AVChannelLayout swrLayout;
    float *out;
    int outCapacity;
    double clock;
    char layout[64];
};

GFAudio *gf_audio_open(const GFDemuxer *d, int stream, int channels, int rate, double dialogue) {
    if (stream < 0 || stream >= (int)d->format->nb_streams) return NULL;
    const AVStream *s = d->format->streams[stream];
    const AVCodec *codec = avcodec_find_decoder(s->codecpar->codec_id);
    if (!codec) return NULL;
    GFAudio *a = av_mallocz(sizeof(GFAudio));
    a->codec = avcodec_alloc_context3(codec);
    if (avcodec_parameters_to_context(a->codec, s->codecpar) < 0) goto fail;
    a->codec->pkt_timebase = s->time_base;
    if (avcodec_open2(a->codec, codec, NULL) < 0) goto fail;
    a->packet = av_packet_alloc();
    a->frame = av_frame_alloc();
    a->base = s->time_base;
    a->channels = channels; a->rate = rate; a->dialogue = dialogue;
    a->clock = NAN;
    return a;
fail:
    gf_audio_close(a);
    return NULL;
}

int gf_audio_send(GFAudio *a, const GFPacket *packet) {
    av_packet_unref(a->packet);
    if (av_new_packet(a->packet, packet->size) < 0) return GF_ERROR_FORMAT;
    memcpy(a->packet->data, packet->data, packet->size);
    a->packet->pts = isnan(packet->pts) ? AV_NOPTS_VALUE : (int64_t)llround(packet->pts / av_q2d(a->base));
    a->packet->dts = isnan(packet->dts) ? AV_NOPTS_VALUE : (int64_t)llround(packet->dts / av_q2d(a->base));
    a->packet->duration = (int64_t)llround(packet->duration / av_q2d(a->base));
    int r = avcodec_send_packet(a->codec, a->packet);
    // A damaged packet is skipped; the sound goes on with the next one.
    return r == AVERROR(EAGAIN) ? GF_AGAIN : GF_OK;
}

static bool setup(GFAudio *a, const AVFrame *f) {
    AVChannelLayout layout = {0};
    if (f->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC || f->ch_layout.nb_channels <= 0)
        av_channel_layout_default(&layout, f->ch_layout.nb_channels > 0 ? f->ch_layout.nb_channels : 2);
    else
        av_channel_layout_copy(&layout, &f->ch_layout);
    if (a->swr && a->swrRate == f->sample_rate && a->swrFormat == f->format && !av_channel_layout_compare(&a->swrLayout, &layout)) {
        av_channel_layout_uninit(&layout);
        return true;
    }
    swr_free(&a->swr);
    AVChannelLayout target = {0};
    av_channel_layout_default(&target, a->channels);
    if (a->channels == 6) target = (AVChannelLayout)AV_CHANNEL_LAYOUT_5POINT1_BACK;
    if (a->channels == 8) target = (AVChannelLayout)AV_CHANNEL_LAYOUT_7POINT1;
    int ok = swr_alloc_set_opts2(&a->swr, &target, AV_SAMPLE_FMT_FLT, a->rate, &layout, f->format, f->sample_rate, 0, NULL);
    if (ok >= 0 && a->channels == 2 && layout.nb_channels > 2) {
        // Speech lives in the centre. Mixed down at its usual level it drowns under music and effects.
        av_opt_set_double(a->swr, "clev", 0.707 * a->dialogue, 0);
        av_opt_set_double(a->swr, "slev", 0.6, 0);
        av_opt_set_double(a->swr, "lfe_mix_level", 0.25, 0);
    }
    if (ok >= 0) ok = swr_init(a->swr);
    if (ok < 0) { swr_free(&a->swr); av_channel_layout_uninit(&layout); return false; }
    a->swrRate = f->sample_rate;
    a->swrFormat = f->format;
    av_channel_layout_uninit(&a->swrLayout);
    a->swrLayout = layout;
    av_channel_layout_describe(&layout, a->layout, sizeof(a->layout));
    return true;
}

int gf_audio_receive(GFAudio *a, const float **data, int *frames, double *pts) {
    for (;;) {
        int r = avcodec_receive_frame(a->codec, a->frame);
        if (r == AVERROR(EAGAIN)) return GF_AGAIN;
        if (r == AVERROR_EOF) return GF_EOF;
        if (r < 0) return GF_AGAIN;
        AVFrame *f = a->frame;
        if (f->nb_samples <= 0 || f->sample_rate <= 0 || !setup(a, f)) { av_frame_unref(f); continue; }
        double start = f->best_effort_timestamp != AV_NOPTS_VALUE ? f->best_effort_timestamp * av_q2d(a->base) : a->clock;
        if (isnan(start)) start = 0;
        int most = swr_get_out_samples(a->swr, f->nb_samples) + 32;
        if (most > a->outCapacity) {
            av_free(a->out);
            a->outCapacity = most;
            a->out = av_malloc((size_t)most * a->channels * sizeof(float));
        }
        uint8_t *out[1] = {(uint8_t *)a->out};
        // The resampler holds a few samples back: what comes out first is from before this frame.
        double delay = (double)swr_get_delay(a->swr, a->rate) / a->rate;
        int n = swr_convert(a->swr, out, most, (const uint8_t **)f->extended_data, f->nb_samples);
        a->clock = start + (double)f->nb_samples / f->sample_rate;
        av_frame_unref(f);
        if (n <= 0) continue;
        // Damaged data can decode to noise far beyond full scale: that block is silenced.
        for (int i = 0; i < n * a->channels; i++) {
            float v = a->out[i];
            if (!(fabsf(v) < 4)) { memset(a->out, 0, (size_t)n * a->channels * sizeof(float)); break; }
        }
        *data = a->out;
        *frames = n;
        *pts = start - delay;
        return GF_OK;
    }
}

void gf_audio_flush(GFAudio *a) {
    avcodec_flush_buffers(a->codec);
    swr_free(&a->swr);
    av_channel_layout_uninit(&a->swrLayout);
    a->clock = NAN;
}

const char *gf_audio_layout(const GFAudio *a) { return a->layout; }

void gf_audio_close(GFAudio *a) {
    if (!a) return;
    av_packet_free(&a->packet);
    av_frame_free(&a->frame);
    avcodec_free_context(&a->codec);
    swr_free(&a->swr);
    av_channel_layout_uninit(&a->swrLayout);
    av_free(a->out);
    av_free(a);
}

// MARK: Video

struct GFVideo {
    AVCodecContext *codec;
    AVPacket *packet;
    AVFrame *frame, *whole;
    AVRational guess;                 // the shape of its pixels, by the file
    bool fields, ended;
    AVFilterGraph *graph;
    AVFilterContext *in, *out;
    int width, height, format;
};

static const AVRational micro = { 1, 1000000 };

static const AVCodec *video_decoder(enum AVCodecID id) {
    const AVCodec *codec = avcodec_find_decoder(id);
    return codec && codec->type == AVMEDIA_TYPE_VIDEO ? codec : NULL;
}

bool gf_video_can(const char *name) {
    const AVCodecDescriptor *d = avcodec_descriptor_get_by_name(name);
    return d && video_decoder(d->id);
}

GFVideo *gf_video_open(const GFDemuxer *d, int stream, bool fields) {
    if (stream < 0 || stream >= (int)d->format->nb_streams) return NULL;
    AVStream *s = d->format->streams[stream];
    const AVCodec *codec = video_decoder(s->codecpar->codec_id);
    if (!codec) return NULL;
    GFVideo *v = av_mallocz(sizeof(GFVideo));
    v->codec = avcodec_alloc_context3(codec);
    if (avcodec_parameters_to_context(v->codec, s->codecpar) < 0) goto fail;
    v->codec->pkt_timebase = micro;
    v->codec->framerate = s->avg_frame_rate;
    v->codec->thread_count = 0;
    v->codec->thread_type = FF_THREAD_FRAME | FF_THREAD_SLICE;
    if (avcodec_open2(v->codec, codec, NULL) < 0) goto fail;
    v->packet = av_packet_alloc();
    v->frame = av_frame_alloc();
    v->whole = av_frame_alloc();
    v->fields = fields;
    v->guess = av_guess_sample_aspect_ratio(d->format, s, NULL);
    return v;
fail:
    gf_video_close(v);
    return NULL;
}

int gf_video_send(GFVideo *v, const uint8_t *data, int size, double pts, double dts, double duration) {
    if (!data) { avcodec_send_packet(v->codec, NULL); return GF_OK; }
    av_packet_unref(v->packet);
    if (av_new_packet(v->packet, size) < 0) return GF_ERROR_FORMAT;
    memcpy(v->packet->data, data, size);
    v->packet->pts = isnan(pts) ? AV_NOPTS_VALUE : llround(pts * 1e6);
    v->packet->dts = isnan(dts) ? AV_NOPTS_VALUE : llround(dts * 1e6);
    v->packet->duration = llround(duration * 1e6);
    // A damaged packet is skipped; the picture goes on with the next one.
    return avcodec_send_packet(v->codec, v->packet) == AVERROR(EAGAIN) ? GF_AGAIN : GF_OK;
}

static bool video_graph(GFVideo *v, const AVFrame *f) {
    if (v->graph && v->width == f->width && v->height == f->height && v->format == f->format) return true;
    avfilter_graph_free(&v->graph);
    v->graph = avfilter_graph_alloc();
    v->width = f->width; v->height = f->height; v->format = f->format;
    char arguments[256];
    snprintf(arguments, sizeof(arguments), "video_size=%dx%d:pix_fmt=%d:time_base=1/1000000:pixel_aspect=%d/%d:colorspace=%d:range=%d",
             f->width, f->height, f->format, f->sample_aspect_ratio.num, f->sample_aspect_ratio.den > 0 ? f->sample_aspect_ratio.den : 1, f->colorspace, f->color_range);
    AVFilterContext *whole = NULL;
    // A picture for each half, as television showed them: movement stays as smooth as it was. Only those that say they're made of halves.
    bool ok = avfilter_graph_create_filter(&v->in, avfilter_get_by_name("buffer"), "in", arguments, NULL, v->graph) >= 0
        && avfilter_graph_create_filter(&whole, avfilter_get_by_name("bwdif"), "whole", "mode=send_field:parity=auto:deint=interlaced", NULL, v->graph) >= 0
        && avfilter_graph_create_filter(&v->out, avfilter_get_by_name("buffersink"), "out", NULL, NULL, v->graph) >= 0
        && avfilter_link(v->in, 0, whole, 0) >= 0 && avfilter_link(whole, 0, v->out, 0) >= 0
        && avfilter_graph_config(v->graph, NULL) >= 0;
    if (!ok) { avfilter_graph_free(&v->graph); v->fields = false; }
    return ok;
}

static void describe_picture(const GFVideo *v, const AVFrame *f, AVRational base, GFPicture *out) {
    memset(out, 0, sizeof(GFPicture));
    const AVPixFmtDescriptor *d = av_pix_fmt_desc_get(f->format);
    int64_t t = f->pts != AV_NOPTS_VALUE ? f->pts : f->best_effort_timestamp;
    out->pts = t == AV_NOPTS_VALUE ? NAN : t * av_q2d(base);
    out->duration = f->duration > 0 ? f->duration * av_q2d(base) : 0;
    out->width = f->width; out->height = f->height;
    bool planar = d && !(d->flags & (AV_PIX_FMT_FLAG_RGB | AV_PIX_FMT_FLAG_HWACCEL | AV_PIX_FMT_FLAG_BE | AV_PIX_FMT_FLAG_PAL)) && (d->nb_components == 1 || (d->flags & AV_PIX_FMT_FLAG_PLANAR));
    out->bits = planar ? d->comp[0].depth : 0;
    out->chromaX = planar && d->nb_components > 1 ? d->log2_chroma_w : 1;
    out->chromaY = planar && d->nb_components > 1 ? d->log2_chroma_h : 1;
    out->primaries = f->color_primaries; out->transfer = f->color_trc; out->matrix = f->colorspace;
    out->fullRange = f->color_range == AVCOL_RANGE_JPEG;
    AVRational sar = v->guess.num > 0 ? v->guess : f->sample_aspect_ratio;
    out->sampleAspect = sar.num > 0 && sar.den > 0 ? av_q2d(sar) : 1;
    out->frame = f;
}

int gf_video_receive(GFVideo *v, GFPicture *out) {
    for (;;) {
        if (v->graph) {
            av_frame_unref(v->whole);
            int r = av_buffersink_get_frame(v->out, v->whole);
            if (r >= 0) { describe_picture(v, v->whole, av_buffersink_get_time_base(v->out), out); return GF_OK; }
            if (r == AVERROR_EOF) return GF_EOF;
        }
        av_frame_unref(v->frame);
        int r = avcodec_receive_frame(v->codec, v->frame);
        if (r == AVERROR(EAGAIN)) return GF_AGAIN;
        if (r == AVERROR_EOF) {
            // What the halves still hold back.
            if (v->graph && !v->ended) { v->ended = true; if (av_buffersrc_add_frame(v->in, NULL) >= 0) continue; }
            return GF_EOF;
        }
        if (r < 0) return GF_AGAIN;
        // By the order they're shown in; the time in the file may be the one they're decoded at.
        v->frame->pts = v->frame->best_effort_timestamp;
        if (v->fields && v->frame->pts != AV_NOPTS_VALUE && video_graph(v, v->frame)) {
            if (av_buffersrc_add_frame(v->in, v->frame) >= 0) continue;
        }
        describe_picture(v, v->frame, micro, out);
        return GF_OK;
    }
}

void gf_video_copy(const GFPicture *p, uint8_t *luma, int lumaStride, uint8_t *chroma, int chromaStride, int chromaX, int chromaY) {
    const AVFrame *f = p->frame;
    const int width = p->width, height = p->height, up = 16 - p->bits;
    const int cw = (width + (1 << chromaX) - 1) >> chromaX, ch = (height + (1 << chromaY) - 1) >> chromaY;
    const int sw = (width + (1 << p->chromaX) - 1) >> p->chromaX, sh = (height + (1 << p->chromaY) - 1) >> p->chromaY;
    const bool same = chromaX == p->chromaX, grey = !f->data[1];
    for (int y = 0; y < height; y++) {
        const uint8_t *from = f->data[0] + (ptrdiff_t)y * f->linesize[0];
        uint8_t *to = luma + (ptrdiff_t)y * lumaStride;
        if (p->bits == 8) { memcpy(to, from, width); continue; }
        const uint16_t *a = (const uint16_t *)from; uint16_t *b = (uint16_t *)to;
        for (int x = 0; x < width; x++) b[x] = (uint16_t)(a[x] << up);
    }
    for (int y = 0; y < ch; y++) {
        int line = (y << chromaY) >> p->chromaY;
        if (line >= sh) line = sh - 1;
        uint8_t *to = chroma + (ptrdiff_t)y * chromaStride;
        if (grey) {
            if (p->bits == 8) memset(to, 128, (size_t)cw * 2); else for (int x = 0; x < cw * 2; x++) ((uint16_t *)to)[x] = 0x8000;
            continue;
        }
        const uint8_t *u = f->data[1] + (ptrdiff_t)line * f->linesize[1], *v = f->data[2] + (ptrdiff_t)line * f->linesize[2];
        if (p->bits == 8) {
            if (same) for (int x = 0; x < cw; x++) { to[2 * x] = u[x]; to[2 * x + 1] = v[x]; }
            else for (int x = 0; x < cw; x++) { int i = (x << chromaX) >> p->chromaX; if (i >= sw) i = sw - 1; to[2 * x] = u[i]; to[2 * x + 1] = v[i]; }
        } else {
            const uint16_t *u16 = (const uint16_t *)u, *v16 = (const uint16_t *)v; uint16_t *t16 = (uint16_t *)to;
            if (same) for (int x = 0; x < cw; x++) { t16[2 * x] = (uint16_t)(u16[x] << up); t16[2 * x + 1] = (uint16_t)(v16[x] << up); }
            else for (int x = 0; x < cw; x++) { int i = (x << chromaX) >> p->chromaX; if (i >= sw) i = sw - 1; t16[2 * x] = (uint16_t)(u16[i] << up); t16[2 * x + 1] = (uint16_t)(v16[i] << up); }
        }
    }
}

void gf_video_flush(GFVideo *v) {
    avcodec_flush_buffers(v->codec);
    avfilter_graph_free(&v->graph);
    v->ended = false;
}

void gf_video_close(GFVideo *v) {
    if (!v) return;
    avfilter_graph_free(&v->graph);
    av_packet_free(&v->packet);
    av_frame_free(&v->frame);
    av_frame_free(&v->whole);
    avcodec_free_context(&v->codec);
    av_free(v);
}

// MARK: Subtitles

struct GFSubtitles {
    AVCodecContext *codec;
    AVPacket *packet;
    AVSubtitle sub;
    bool hasSub;
    AVRational base;
    uint8_t *rgba;
    int rgbaSize;
};

GFSubtitles *gf_subtitles_open(const GFDemuxer *d, int stream) {
    if (stream < 0 || stream >= (int)d->format->nb_streams) return NULL;
    const AVStream *s = d->format->streams[stream];
    const AVCodec *codec = avcodec_find_decoder(s->codecpar->codec_id);
    if (!codec) return NULL;
    GFSubtitles *t = av_mallocz(sizeof(GFSubtitles));
    t->codec = avcodec_alloc_context3(codec);
    if (avcodec_parameters_to_context(t->codec, s->codecpar) < 0) goto fail;
    t->codec->pkt_timebase = s->time_base;
    if (avcodec_open2(t->codec, codec, NULL) < 0) goto fail;
    t->packet = av_packet_alloc();
    t->base = s->time_base;
    return t;
fail:
    gf_subtitles_close(t);
    return NULL;
}

GFSubtitles *gf_subtitles_open_alone(const char *name, const uint8_t *extradata, int extradataSize) {
    const AVCodecDescriptor *d = avcodec_descriptor_get_by_name(name);
    const AVCodec *codec = d ? avcodec_find_decoder(d->id) : NULL;
    if (!codec) return NULL;
    GFSubtitles *t = av_mallocz(sizeof(GFSubtitles));
    t->codec = avcodec_alloc_context3(codec);
    if (extradata && extradataSize > 0) {
        t->codec->extradata = av_mallocz(extradataSize + AV_INPUT_BUFFER_PADDING_SIZE);
        memcpy(t->codec->extradata, extradata, extradataSize);
        t->codec->extradata_size = extradataSize;
    }
    t->base = (AVRational){ 1, 1000 };
    t->codec->pkt_timebase = t->base;
    if (avcodec_open2(t->codec, codec, NULL) < 0) { gf_subtitles_close(t); return NULL; }
    t->packet = av_packet_alloc();
    return t;
}

int gf_subtitles_decode(GFSubtitles *t, const GFPacket *packet, GFSubtitle *out) {
    if (t->hasSub) { avsubtitle_free(&t->sub); t->hasSub = false; }
    av_packet_unref(t->packet);
    if (av_new_packet(t->packet, packet->size) < 0) return -1;
    memcpy(t->packet->data, packet->data, packet->size);
    t->packet->pts = isnan(packet->pts) ? AV_NOPTS_VALUE : (int64_t)llround(packet->pts / av_q2d(t->base));
    t->packet->dts = t->packet->pts;
    t->packet->duration = (int64_t)llround(packet->duration / av_q2d(t->base));
    int got = 0;
    if (avcodec_decode_subtitle2(t->codec, &t->sub, &got, t->packet) < 0 || !got) return 0;
    t->hasSub = true;
    double base = isnan(packet->pts) ? 0 : packet->pts;
    if (t->sub.pts != AV_NOPTS_VALUE) base = (double)t->sub.pts / AV_TIME_BASE;
    out->start = base + t->sub.start_display_time / 1000.0;
    out->end = t->sub.end_display_time && t->sub.end_display_time != UINT32_MAX ? base + t->sub.end_display_time / 1000.0 : NAN;
    if (isnan(out->end) && packet->duration > 0) out->end = (isnan(packet->pts) ? 0 : packet->pts) + packet->duration;
    out->count = (int)t->sub.num_rects;
    return 1;
}

void gf_subtitles_rect(GFSubtitles *t, int index, GFSubtitleRect *out) {
    memset(out, 0, sizeof(GFSubtitleRect));
    if (!t->hasSub || index < 0 || index >= (int)t->sub.num_rects) return;
    const AVSubtitleRect *r = t->sub.rects[index];
    out->canvasWidth = t->codec->width;
    out->canvasHeight = t->codec->height;
    if (r->type == SUBTITLE_BITMAP && r->w > 0 && r->h > 0 && r->data[0] && r->data[1]) {
        int size = r->w * r->h * 4;
        if (size > t->rgbaSize) { av_free(t->rgba); t->rgba = av_malloc(size); t->rgbaSize = size; }
        const uint32_t *palette = (const uint32_t *)r->data[1];
        for (int y = 0; y < r->h; y++) {
            for (int x = 0; x < r->w; x++) {
                uint32_t c = palette[r->data[0][y * r->linesize[0] + x]];
                uint8_t *p = t->rgba + (y * r->w + x) * 4;
                uint8_t alpha = c >> 24;
                // Premultiplied, as Core Graphics wants it.
                p[0] = (uint8_t)(((c >> 16) & 0xff) * alpha / 255);
                p[1] = (uint8_t)(((c >> 8) & 0xff) * alpha / 255);
                p[2] = (uint8_t)((c & 0xff) * alpha / 255);
                p[3] = alpha;
            }
        }
        out->isBitmap = 1;
        out->x = r->x; out->y = r->y; out->width = r->w; out->height = r->h;
        out->rgba = t->rgba;
    } else if (r->type == SUBTITLE_ASS && r->ass) {
        out->text = r->ass;
    } else if (r->text) {
        out->text = r->text;
    }
}

const char *gf_subtitles_header(const GFSubtitles *t) { return t->codec->subtitle_header ? (const char *)t->codec->subtitle_header : ""; }

void gf_subtitles_close(GFSubtitles *t) {
    if (!t) return;
    if (t->hasSub) avsubtitle_free(&t->sub);
    av_packet_free(&t->packet);
    avcodec_free_context(&t->codec);
    av_free(t->rgba);
    av_free(t);
}
