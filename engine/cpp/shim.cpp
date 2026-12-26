// LibRaw ile Rust arasındaki ince C katmanı.
// Çıktı: demosaic edilmiş, beyaz dengesi çarpanları uygulanmış, kamera renk
// uzayında, doğrusal 16 bit RGB. Renk dönüşümü ve ton işlemleri motorda yapılır.
#include "libraw/libraw.h"
#include <cstring>
#include <ctime>
#include <new>

extern "C" {
struct NgRaw {
  int32_t width, height;
  uint16_t *data;
  float cam_xyz[9]; // XYZ -> kamera
  float rgb_cam[9]; // beyaz dengeli kamera -> doğrusal sRGB
  float mul[3];     // uygulanmış beyaz dengesi çarpanları
  int32_t damaged; // dosyanın bir kısmı okunamadı
  float iso, shutter, aperture, focal;
  char make[64], model[64], lens[128], date[20];
  void *owner;
};

void ng_raw_free(NgRaw *r) {
  if (r->owner) LibRaw::dcraw_clear_mem((libraw_processed_image_t *)r->owner);
  r->owner = nullptr;
  r->data = nullptr;
}

int ng_raw_decode(const uint8_t *buf, size_t len, NgRaw *out) {
  try {
    memset(out, 0, sizeof *out);
    LibRaw *lr = new (std::nothrow) LibRaw();
    if (!lr) return LIBRAW_UNSUFFICIENT_MEMORY;
    struct Guard { LibRaw *p; ~Guard() { delete p; } } guard{lr};
    auto &p = lr->imgdata.params;
    p.output_bps = 16;
    p.output_color = 0; // kamera uzayı
    p.gamm[0] = p.gamm[1] = 1.0;
    p.no_auto_bright = 1;
    p.use_camera_wb = 1;
    p.highlight = 2; // patlayan kanalları harmanla, üst bölge bilgisini koru
    int e;
    if ((e = lr->open_buffer((void *)buf, len))) return e;
    if ((e = lr->unpack())) return e;
    out->damaged = lr->error_count() > 0;
    if ((e = lr->dcraw_process())) return e;
    libraw_processed_image_t *img = lr->dcraw_make_mem_image(&e);
    if (!img) return e ? e : LIBRAW_UNSPECIFIED_ERROR;
    if (img->type != LIBRAW_IMAGE_BITMAP || img->bits != 16 || img->colors != 3) {
      LibRaw::dcraw_clear_mem(img);
      return LIBRAW_FILE_UNSUPPORTED;
    }
    out->width = img->width;
    out->height = img->height;
    out->data = (uint16_t *)img->data;
    out->owner = img;
    const auto &c = lr->imgdata.color;
    for (int i = 0; i < 3; i++) {
      out->mul[i] = c.pre_mul[i];
      for (int j = 0; j < 3; j++) {
        out->cam_xyz[i * 3 + j] = c.cam_xyz[i][j];
        out->rgb_cam[i * 3 + j] = c.rgb_cam[i][j];
      }
    }
    const auto &o = lr->imgdata.other;
    out->iso = o.iso_speed;
    out->shutter = o.shutter;
    out->aperture = o.aperture;
    out->focal = o.focal_len;
    strncpy(out->make, lr->imgdata.idata.make, 63);
    strncpy(out->model, lr->imgdata.idata.model, 63);
    strncpy(out->lens, lr->imgdata.lens.Lens, 127);
    // LibRaw çekim saatini yerel saat sayarak çevirir; aynı yolla geri al.
    if (o.timestamp > 0)
      if (const tm *t = localtime(&o.timestamp))
        strftime(out->date, sizeof out->date, "%Y:%m:%d %H:%M:%S", t);
    return 0;
  } catch (...) {
    return LIBRAW_UNSPECIFIED_ERROR;
  }
}

struct NgThumb {
  int32_t width, height; // bitmap; JPEG'de 0
  int32_t flip;          // 0, 3 (180), 5 (sola 90), 6 (sağa 90)
  const uint8_t *data;
  size_t len;
  void *owner;
};

void ng_raw_thumb_free(NgThumb *t) {
  if (t->owner) LibRaw::dcraw_clear_mem((libraw_processed_image_t *)t->owner);
  t->owner = nullptr;
}

// Kameranın RAW içine koyduğu önizleme.
int ng_raw_thumb(const uint8_t *buf, size_t len, NgThumb *out) {
  try {
    memset(out, 0, sizeof *out);
    LibRaw *lr = new (std::nothrow) LibRaw();
    if (!lr) return LIBRAW_UNSUFFICIENT_MEMORY;
    struct Guard { LibRaw *p; ~Guard() { delete p; } } guard{lr};
    int e;
    if ((e = lr->open_buffer((void *)buf, len))) return e;
    if ((e = lr->unpack_thumb())) return e;
    libraw_processed_image_t *img = lr->dcraw_make_mem_thumb(&e);
    if (!img) return e ? e : LIBRAW_UNSPECIFIED_ERROR;
    if (img->type == LIBRAW_IMAGE_BITMAP) {
      if (img->bits != 8 || img->colors != 3) {
        LibRaw::dcraw_clear_mem(img);
        return LIBRAW_UNSUPPORTED_THUMBNAIL;
      }
      out->width = img->width;
      out->height = img->height;
    } else if (img->type != LIBRAW_IMAGE_JPEG) {
      LibRaw::dcraw_clear_mem(img);
      return LIBRAW_UNSUPPORTED_THUMBNAIL;
    }
    out->flip = lr->imgdata.sizes.flip;
    out->data = img->data;
    out->len = img->data_size;
    out->owner = img;
    return 0;
  } catch (...) {
    return LIBRAW_UNSPECIFIED_ERROR;
  }
}

const char *ng_raw_error(int e) { return LibRaw::strerror(e); }
}
