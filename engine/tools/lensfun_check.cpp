// tests/lensfun.txt dosyasını üretir: Lensfun kitaplığının D90 için hesapladığı
// konumlar ve ışık düzeltmesi. Lensfun derlendikten sonra:
//   g++ lensfun_check.cpp -Ibuild -Lbuild/libs/lensfun -llensfun && ./a.out lensfun/data/db
#include <cstdio>
#include <vector>
#include "lensfun.h"
int main(int, char **v) {
  lfDatabase db;
  db.Load(v[1]);
  const lfCamera *cam = db.FindCameras("Nikon Corporation", "Nikon D90")[0];
  struct { const char *name; float focal, aperture; } shots[] = {
      {"Nikon AF-S DX Zoom-Nikkor 18-105mm f/3.5-5.6G ED VR", 18, 3.5},
      {"Nikon AF-S DX Zoom-Nikkor 18-105mm f/3.5-5.6G ED VR", 42, 5},
      {"Nikon AF-S DX Zoom-Nikkor 18-105mm f/3.5-5.6G ED VR", 105, 8},
      {"Nikon AF-S DX Nikkor 35mm f/1.8G", 35, 1.8},
      {"Nikon AF Nikkor 50mm f/1.4D", 50, 2.8},
      {"Nikon AF Nikkor 85mm f/1.8D", 85, 4},
      {"Nikon AF-S DX Zoom-Nikkor 16-85mm f/3.5-5.6G ED VR", 20, 11},
  };
  const int W = 4288, H = 2848;
  for (auto &s : shots) {
    const lfLens *lens = nullptr;
    float best = 1e9;
    for (const lfLens *const *l = db.GetLenses(); *l; l++) {
      float r = cam->CropFactor / (*l)->CropFactor;
      if (!strcmp((*l)->Model, s.name) && r >= 0.96 && r < best) lens = *l, best = r;
    }
    lfModifier m(lens, s.focal, cam->CropFactor, W, H, LF_PF_F32, false);
    m.EnableDistortionCorrection();
    m.EnableTCACorrection();
    lfModifier shade(lens, s.focal, cam->CropFactor, W, H, LF_PF_F32, false);
    shade.EnableVignettingCorrection(s.aperture, 1000);
    printf("%s\t%g\t%g", s.name, s.focal, s.aperture);
    for (int i = 0; i < 6; i++) {
      float x = 2143 - i * 420, y = 1423 + i * 280, p[6], c[3] = {.1f, .1f, .1f};
      if (!m.ApplySubpixelGeometryDistortion(x, y, 1, 1, p)) return 1;
      shade.ApplyColorModification(c, x, y, 1, 1, LF_CR_3(RED, GREEN, BLUE), 12);
      printf("\t%g\t%g", x, y);
      for (float f : p) printf("\t%.3f", f);
      printf("\t%.5f", c[1] / .1f);
    }
    printf("\n");
  }
}
