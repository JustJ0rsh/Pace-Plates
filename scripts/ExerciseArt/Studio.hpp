#pragma once
// Offline orthographic studio. All distances in centimetres, +X forward, +Z up.
#include <algorithm>
#include <array>
#include <cmath>
#include <stdexcept>
#include <filesystem>
#include <functional>
#include <map>
#include <string>
#include <vector>
#include <fstream>
#include <webp/encode.h>
#include <webp/mux.h>

using std::abs, std::max, std::min, std::sqrt, std::string, std::vector;
constexpr double tau = 6.283185307179586;
double sn(double degrees) {
    return sin(degrees * tau / 360);
}
double cs(double degrees) {
    return cos(degrees * tau / 360);
}
double clamp(double x) {
    return std::clamp(x, 0., 1.);
}
double ease(double t) {
    t = clamp(t);
    return t * t * (3 - 2 * t);
}
double ramp(double a, double b, double t) {
    return ease((t - a) / (b - a));
}
double cycle(double t) {
    return t - floor(t);
}
double wave(double t) {
    return .5 - .5 * cos(tau * t);
}
template <class T> T mix(T a, T b, double t) {
    return a + (b - a) * t;
}

struct V {
    double x = 0, y = 0, z = 0;
    V operator+(V b) const { return {x + b.x, y + b.y, z + b.z}; }
    V operator-(V b) const { return {x - b.x, y - b.y, z - b.z}; }
    V operator-() const { return {-x, -y, -z}; }
    V operator*(double k) const { return {x * k, y * k, z * k}; }
    V operator/(double k) const { return *this * (1 / k); }
    double dot(V b) const { return x * b.x + y * b.y + z * b.z; }
    V cross(V b) const { return {y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x}; }
    double length() const { return sqrt(dot(*this)); }
    V unit() const { return *this / max(1e-10, length()); }
    V reject(V axis) const { return *this - axis * dot(axis); }
    V rotate(V axis, double d) const {
        return *this * cs(d) + axis.cross(*this) * sn(d) + axis * (dot(axis) * (1 - cs(d)));
    }
};
constexpr V X{1, 0, 0}, Y{0, 1, 0}, Z{0, 0, 1};
V up(double tilt) {
    return X * sn(tilt) + Z * cs(tilt);
}
V ahead(double rise) {
    return X * cs(rise) + Z * sn(rise);
}
V ortho(V axis, V hint) {
    if (abs(hint.unit().dot(axis)) > .99999) hint = abs(axis.x) < .8 ? X : Y;
    return hint.reject(axis).unit();
}

enum Material { skin, shirt, shorts, trim, sole, steel, pad, blue, chrome, wood, band };
struct Vertex {
    V p, n;
};
struct Triangle {
    Vertex a, b, c;
    Material m;
};
struct Ring {
    double h, width, depth, shift = 0;
};

struct Athlete;
struct Scene {
    vector<Triangle> triangles;
    struct Joint {
        V position;
        double boneLength;
    };
    vector<Joint> joints;
    std::function<void(const Athlete&)> inspect;
    // A soft floor reference makes takeoff and landing visible in airborne movements.
    double groundRadius = 0, groundCenter = 4;
    double yaw = 24, pitch = 8;
    void view(double a, double e = 8) {
        yaw = a;
        pitch = e;
    }
    // A profile along the bone, with an independent front/back offset at each ring.
    void loft(V origin, V axis, V side, Material m, const vector<Ring>& rings, int count = 20) {
        axis = axis.unit();
        side = ortho(axis, side);
        const V front = side.cross(axis);
        vector<Vertex> last(count), now(count);
        for (int i = 0; i < int(rings.size()); ++i) {
            Ring a = rings[max(i - 1, 0)], b = rings[i], c = rings[min(i + 1, int(rings.size() - 1))];
            for (int j = 0; j < count; ++j) {
                double x = cos(tau * j / count), y = sin(tau * j / count);
                V along = axis * (c.h - a.h) + side * ((c.width - a.width) * x) +
                          front * ((c.depth - a.depth) * y + c.shift - a.shift);
                V across = side * (-max(.01, b.width) * y) + front * (max(.01, b.depth) * x);
                now[j] = {origin + axis * b.h + side * (b.width * x) + front * (b.depth * y + b.shift),
                          along.cross(across).unit()};
            }
            if (i)
                for (int j = 0; j < count; ++j) {
                    int k = (j + 1) % count;
                    triangles.push_back({last[j], now[j], now[k], m});
                    triangles.push_back({last[j], now[k], last[k], m});
                }
            last.swap(now);
        }
    }
    void oval(V p, V axis, double length, double width, double depth, Material m, V side = Y) {
        vector<Ring> profile;
        for (int i = 0; i <= 12; ++i) {
            double h = -90 + 15 * i;
            profile.push_back({length * sn(h), width * cs(h), depth * cs(h)});
        }
        loft(p, axis, side, m, profile, 16);
    }
    void ball(V p, double r, Material m) { oval(p, Z, r, r, r, m); }
    void rod(V a, V b, double r, Material m, int n = 12) {
        double d = (b - a).length();
        if (d < .01) return;
        double e = min(.15 * d, .18 * r);
        loft(a, b - a, Y, m,
             {{0, 0, 0}, {0, r - e, r - e}, {e, r, r}, {d - e, r, r}, {d, r - e, r - e}, {d, 0, 0}}, n);
    }
    void box(V center, V dimensions, Material m, V direction = X, V side = Y) {
        V u = direction.unit(), v = ortho(u, side), w = u.cross(v);
        V axes[] = {u, v, w},
          half[] = {u * (dimensions.x / 2), v * (dimensions.y / 2), w * (dimensions.z / 2)};
        for (int i = 0; i < 3; i++)
            for (double s : {-1., 1.}) {
                V p = center + half[i] * s, n = axes[i] * s, b = half[(i + 1) % 3], c = half[(i + 2) % 3];
                Vertex f{p + b + c, n}, g{p + b - c, n}, h{p - b - c, n}, j{p - b + c, n};
                triangles.push_back({f, g, h, m});
                triangles.push_back({h, j, f, m});
            }
    }
    void beam(V a, V b, double w, Material m = steel, double height = 0, V side = Y) {
        box((a + b) * .5, {(a - b).length(), w, height ? height : w}, m, b - a, side);
    }
};

struct Camera {
    V right, vertical, eye;
    double l = 1e5, r = -1e5, b = 1e5, t = -1e5;
    Camera(const Scene& scene) {
        right = {cs(scene.yaw), sn(scene.yaw), 0};
        eye = right.cross(Z) * cs(scene.pitch) + Z * sn(scene.pitch);
        vertical = eye.cross(right);
    }
    void fit(const Scene& scene) {
        for (auto& tri : scene.triangles)
            for (auto p : {tri.a.p, tri.b.p, tri.c.p}) {
                double x = p.dot(right), y = p.dot(vertical);
                l = min(l, x);
                r = max(r, x);
                b = min(b, y);
                t = max(t, y);
            }
    }
    double span() const { return max(r - l, t - b) * 1.107; }
};

struct Pixel {
    float depth = -1e5, light = 0;
    Material m = skin;
};
struct Raster {
    static constexpr int size = 256, aa = 2, width = size * aa;
    vector<Pixel> buffer = vector<Pixel>(width * width);
    Camera camera;
    double scale;
    explicit Raster(Camera cam) : camera(cam), scale(width / camera.span()) {}
    V project(V a) const {
        return {(a.dot(camera.right) - (camera.l + camera.r) * .5) * scale + width * .5,
                ((camera.b + camera.t) * .5 - a.dot(camera.vertical)) * scale + width * .5,
                a.dot(camera.eye) * scale};
    }
    void draw(const Triangle& tri) {
        V a = project(tri.a.p), b = project(tri.b.p), c = project(tri.c.p);
        V e = b - a, f = c - a;
        double det = e.x * f.y - e.y * f.x;
        if (abs(det) < .001) return;
        int x0 = max(0, int(min({a.x, b.x, c.x}))), x1 = min(width - 1, int(max({a.x, b.x, c.x})));
        int y0 = max(0, int(min({a.y, b.y, c.y}))), y1 = min(width - 1, int(max({a.y, b.y, c.y})));
        for (int y = y0; y <= y1; y++)
            for (int x = x0; x <= x1; x++) {
                double dx = x + .5 - a.x, dy = y + .5 - a.y;
                double u = (dx * f.y - dy * f.x) / det, v = (dy * e.x - dx * e.y) / det;
                if (u < 0 || v < 0 || u + v > 1) continue;
                double dz = a.z + e.z * u + f.z * v;
                Pixel& p = buffer[y * width + x];
                if (p.depth >= dz) continue;
                V n = (tri.a.n * (1 - u - v) + tri.b.n * u + tri.c.n * v).unit();
                double nx = n.dot(camera.right), ny = n.dot(camera.vertical), nz = n.dot(camera.eye);
                double diffuse = max(0., -.46 * nx + .72 * ny + .52 * nz);
                double key = max(0., -.30 * nx + .43 * ny + .852 * nz);
                double rim = max(0., .77 * nx + .57 * ny - .29 * nz);
                double spec = pow(key, 20) * (tri.m == chrome ? .56 : .16);
                p = {(float)dz,
                     (float)(.31 + .07 * ny + .54 * diffuse + spec + .47 * rim * rim + .07 * (1 - nz)),
                     tri.m};
            }
    }
    // Contact shadows at three scales. Bound the depth falloff so distant limbs stay readable.
    double shade(int x, int y, const Pixel& p) const {
        double occ = 0;
        constexpr int rays[][2] = {{2, 1},  {-1, 2},  {-2, -1}, {1, -2},  {5, -3},   {3, 5},
                                   {-5, 3}, {-3, -5}, {12, 4},  {-4, 12}, {-12, -4}, {4, -12}};
        for (auto& ray : rays) {
            int u = x + ray[0], v = y + ray[1];
            if (u < 0 || u >= width || v < 0 || v >= width) continue;
            double d = buffer[v * width + u].depth - p.depth;
            if (d > 0) occ += clamp(d / (abs(ray[0]) + abs(ray[1])) - .3) * clamp(1 - d / 104);
        }
        return max(.06, p.light * (1 - .067 * occ));
    }
    static V color(Material m, double l, bool edge) {
        // A compact palette leaves space for antialiased edge alpha in lossless WebP.
        auto quantize = [](double t, double n) { return round(clamp(t) * n) / n; };
        if (m == blue || m == band) {
            double t = quantize(m == band ? .24 + .87 * l : l, edge ? 7 : 29);
            V mid{37, 151, 248};
            return t < .7 ? mix(V{7, 39, 86}, mid, t / .7) : mix(mid, V{148, 218, 255}, (t - .7) / .3);
        }
        if (m == wood) return mix(V{60, 37, 8}, V{254, 215, 154}, quantize(l, edge ? 3 : 12));
        if (m == shirt || m == shorts)
            return mix(V{20, 21, 27}, V{117, 120, 128},
                       quantize(m == shirt ? .05 + .92 * l : .72 * l, edge ? 7 : 23));
        constexpr double shades[] = {.945, 0, 0, .49, .93, .50, .29, 0, .84};
        return mix(V{3, 4, 6}, V{255, 254, 252}, quantize(l * shades[m] + .045, edge ? 17 : 59));
    }
    vector<uint8_t> render(const Scene& scene) {
        for (auto& tri : scene.triangles)
            draw(tri);
        vector<uint8_t> pixels(size * size * 4, 0);
        if (scene.groundRadius > 0) {
            V center = project({scene.groundCenter, 0, 0});
            for (int y = 0; y < size; y++) {
                double dy = (aa * (y + .5) - center.y) / (scale * 7);
                if (abs(dy) > 1) continue;
                for (int x = 0; x < size; x++) {
                    double dx = (aa * (x + .5) - center.x) / (scale * scene.groundRadius);
                    double falloff = clamp(1 - dx * dx - dy * dy);
                    pixels[4 * (y * size + x) + 3] = uint8_t(8 * round(13 * falloff * falloff));
                }
            }
        }
        for (int y = 0; y < width; y += aa)
            for (int x = 0; x < width; x += aa) {
                Material m = skin;
                double lum = 0;
                int samples = 0;
                for (int j = 0; j < aa; j++)
                    for (int i = 0; i < aa; i++) {
                        auto p = buffer[(y + j) * width + x + i];
                        if (p.depth < -1e4) continue;
                        m = p.m;
                        lum += shade(x + i, y + j, p);
                        ++samples;
                    }
                if (!samples) continue;
                V rgb = color(m, lum / samples, samples < aa * aa);
                int index = 4 * ((y / aa) * size + x / aa);
                pixels[index] = uint8_t(round(rgb.x));
                pixels[index + 1] = uint8_t(round(rgb.y));
                pixels[index + 2] = uint8_t(round(rgb.z));
                pixels[index + 3] = uint8_t((255 * samples) / (aa * aa));
            }
        return pixels;
    }
};

void ensure(bool ok) {
    if (!ok) throw std::runtime_error("Exercise render failed");
}

template <class RenderFrame>
void writeAnimation(const string& path, int centiseconds, int frameCount, RenderFrame renderFrame) {
    constexpr int size = Raster::size;
    WebPAnimEncoderOptions opts;
    ensure(WebPAnimEncoderOptionsInit(&opts));
    opts.minimize_size = 1;
    opts.anim_params.bgcolor = 0;
    WebPAnimEncoder* encoder = WebPAnimEncoderNew(size, size, &opts);
    ensure(encoder);
    WebPConfig config;
    ensure(WebPConfigInit(&config));
    config.lossless = 1;
    config.method = 4;
    int timestamp = 0;
    for (int i = 0; i < frameCount; i++) {
        auto data = renderFrame(i);
        WebPPicture frame;
        ensure(WebPPictureInit(&frame));
        frame.width = frame.height = size;
        frame.use_argb = 1;
        ensure(WebPPictureImportRGBA(&frame, data.data(), size * 4));
        ensure(WebPAnimEncoderAdd(encoder, &frame, timestamp, &config));
        WebPPictureFree(&frame);
        timestamp += 10 * centiseconds;
    }
    ensure(WebPAnimEncoderAdd(encoder, nullptr, timestamp, nullptr));
    WebPData encoded;
    WebPDataInit(&encoded);
    ensure(WebPAnimEncoderAssemble(encoder, &encoded));
    std::ofstream out(path, std::ios::binary);
    out.write(reinterpret_cast<const char*>(encoded.bytes), encoded.size);
    out.close();
    ensure(out.good());
    WebPDataClear(&encoded);
    WebPAnimEncoderDelete(encoder);
}
