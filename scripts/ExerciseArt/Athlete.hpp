#pragma once
#include "Studio.hpp"

// The joint solver keeps hands on handles and feet on supports as the trunk moves.
V joint(V a, V b, V pole, double proximal, double distal) {
    V axis = (b - a).unit();
    double length = max(.001, (b - a).length());
    double d = std::clamp((length * length + proximal * proximal - distal * distal) / (2 * length), -proximal,
                          proximal);
    return a + axis * d + ortho(axis, pole) * sqrt(max(0., proximal * proximal - d * d));
}
struct Limb {
    V root, bend, end;
    V grip = Y, foot = X, soleUp = Z;
    bool open = false;
    V wrist{}, palm{};
};

struct Athlete {
    Scene& s;
    V hip, shoulders, axis, side, front, hips, look;
    double curve = 0;
    bool swimming = false;
    std::array<Limb, 2> arms, legs;
    static constexpr double thigh = 44, shin = 44, upper = 31, lower = 32;
    static constexpr std::array<double, 2> sides{-1., 1.};
    Limb& arm(double sign) { return arms[sign > 0]; }
    Limb& leg(double sign) { return legs[sign > 0]; }

    Athlete(Scene& scene, V center, V spine = Z, V across = Y, V pelvis = Y, double torso = 54)
        : s(scene), hip(center), shoulders(center + spine.unit() * torso), axis(spine.unit()),
          side(ortho(axis, across)), front(side.cross(axis)), hips(pelvis), look(axis) {
        for (double k : sides) {
            arm(k).root = shoulders + side * (20 * k);
            leg(k).root = hip + hips * (9 * k);
        }
    }
    V backRack() const { return shoulders - front * 9.7 + axis * 3; }
    V frontRack() const { return shoulders + front * 9 + axis * 4; }
    V reach(double k, V hand, V pole, V grip = Y, bool open = false) {
        Limb& a = arm(k);
        a.bend = joint(a.root, hand, pole, upper, lower);
        a.end = hand;
        a.grip = grip;
        a.open = open;
        return hand;
    }
    V poseArm(double k, V bicep, V forearm, V grip = Y, bool open = false) {
        auto& a = arm(k);
        a.bend = a.root + bicep.unit() * upper;
        a.end = a.bend + forearm.unit() * lower;
        a.grip = grip;
        a.open = open;
        return a.end;
    }
    // Keep an independent weight over its elbow as the upper arm opens into the shoulder press.
    V pressFromRack(double k, double t, bool bell) {
        double arc = -55 + 139 * t;
        double turn = (bell ? 8. : 26.) + (bell ? 55. : 40.) * ramp(0, .7, t);
        V plane = X * cs(turn) + Y * (k * sn(turn));
        V forearm = Z - X * (.035 + .11 * sn(180 * t)) -
                    Y * k * ((bell ? .2 : .015) * (1 - t) + .13 * sn(180 * t));
        return poseArm(k, plane * cs(arc) + Z * sn(arc), forearm, X);
    }
    void plant(double k, V ankle, V pole = X, V foot = X, V soleUp = Z) {
        auto& l = leg(k);
        l.bend = joint(l.root, ankle, pole, thigh, shin);
        l.end = ankle;
        l.foot = foot;
        l.soleUp = soleUp;
    }
    void poseLeg(double k, V femur, V calf, V foot = X, V soleUp = Z) {
        auto& l = leg(k);
        l.bend = l.root + femur.unit() * thigh;
        l.end = l.bend + calf.unit() * shin;
        l.foot = foot;
        l.soleUp = soleUp;
    }
    // Rotate the sole with the toe line, including when a hanging leg passes through horizontal.
    void poseLeg(double k, V femur, V calf, double pitch) {
        poseLeg(k, femur, calf, ahead(pitch), up(-pitch));
    }
    void stance(double width = 15, double toes = 10) {
        for (double k : sides)
            plant(k, {0, width * k, 9}, X + Y * (.3 * k), X.rotate(Z, toes * k));
    }
    void folded() {
        for (double k : sides)
            reach(k, shoulders + front * 13 - side * (11 * k) - axis * 5, -axis + front * .5);
    }
    void head() {
        V vertical = look.unit(), lateral = ortho(vertical, swimming ? Y : side), f = lateral.cross(vertical);
        V base = shoulders + axis * 4 + vertical * 4.5 + f * 2;
        s.rod(shoulders - axis * 3, base + vertical * 6, 5.6, skin);
        s.loft(base, vertical, lateral, skin,
               {{0, 2, 2, 6},
                {.7, 4.2, 4.5, 4},
                {3, 6.1, 7, 2.2},
                {7, 7.6, 9, 1},
                {11, 8.0, 9.9, .2},
                {14, 8.1, 10},
                {18, 7.1, 9, -.6},
                {21, 5, 6.7, -1},
                {22.6, 2.4, 3.8, -1},
                {23, 0, 0, -1}});
        for (double k : sides)
            s.oval(base + vertical * 9 + lateral * (7.7 * k), vertical, 2.7, .98, 1.5, skin, lateral);
    }
    void torso() {
        double len = (shoulders - hip).length();
        vector<Ring> profile = {{-8, 11, 7},      {0, 16, 11, -1},    {9, 15, 10},      {11, 15.7, 10.6},
                                {13, 14.8, 10.6}, {14, 14.4, 10},     {21, 14.5, 10.6}, {30, 17.4, 11.3},
                                {39, 20, 12},     {44, 21, 12.8, .4}, {49, 21.5, 11.4}, {53, 19.5, 9.7},
                                {56, 15, 8.5},    {58, 9, 6.6},       {59, 5.7, 5.6}};
        for (auto& ring : profile) {
            ring.shift += curve * sn(180 * clamp(ring.h / 54));
            ring.h *= len / 54;
        }
        s.loft(hip, axis, side, shirt, profile);
        s.oval(hip - axis * 1.3 - front * 1.8, axis, 13, 16.9, 12.5, shorts, hips);
        s.loft(hip, axis, hips, shorts,
               {{-3, 16.6, 12.7, -1.7}, {6, 16.3, 11.9, -.8}, {9, 15.8, 11.1}, {10, 15.2, 10.6}});
        for (double k : sides) {
            V root = arm(k).root;
            s.oval(root - axis * 1.8, axis, 9.6, 8.1, 8.9, skin, side);
            V collar = shoulders + side * (6 * k) + axis * 4;
            s.rod(collar, root, 4.6, shirt);
        }
        head();
    }
    void drawArm(const Limb& a, double k) {
        V wrist = a.wrist.length() > 0 ? a.wrist : mix(a.bend, a.end, 25. / 32);
        V u = (a.bend - a.root).unit(), v = (wrist - a.bend).unit();
        V lateral = ortho(u, side);
        double h = (a.bend - a.root).length(), w = (wrist - a.bend).length() + 7;
        s.loft(a.root, u, lateral, skin,
               {{-4, 5.8, 6},
                {1, 7.2, 7.8},
                {6, 7.3, 7.4},
                {10, 5.9, 6.5},
                {15, 6, 7.4},
                {19, 5.7, 7.1},
                {23, 5, 5.7},
                {h - 3, 4.1, 4.6},
                {h, 4.3, 4.2}});
        s.ball(a.bend, 4.35, skin);
        s.loft(a.bend, v, ortho(v, lateral), skin,
               {{-1, 3.9, 4.2},
                {2, 4.5, 4.6},
                {6, 5.2, 5.3},
                {10, 5, 5.1},
                {17, 3.8, 4},
                {w - 6, 2.9, 2.7},
                {w - 3, 3.3, 2.7}});
        v = (a.end - wrist).unit();
        V fingers = ortho(v, a.grip);
        if (a.open) {
            V extend = v;
            if (a.palm.length() > 0)
                extend = a.palm;
            else if (!swimming && a.end.z < 10 && v.z < -.4)
                extend = mix(X, v, ramp(4, 10, a.end.z)).unit();
            fingers = ortho(extend, a.grip);
            s.oval(a.end + extend * 1.6, extend, 8.9, 4.3, 2.3, skin, fingers);
            s.oval(a.end - fingers * (3 * k), extend, 4.8, 1.8, 2, skin, fingers);
        } else {
            s.oval(a.end - v * 1.2, v, 5.6, 4.8, 3.7, skin, fingers);
            for (int j = 0; j < 4; j++)
                s.oval(a.end + fingers * (j * 2.0 - 3) + v * 1.6, fingers.cross(v), 3.7, 1.21, 2.7, skin,
                       fingers);
            s.oval(a.end - fingers * (2.5 * k) + v.cross(fingers) * 2, v + fingers * (.7 * k), 4, 1.9, 2.3,
                   skin, fingers);
        }
    }
    void drawLeg(const Limb& l, double k) {
        V u = (l.bend - l.root).unit(), v = (l.end - l.bend).unit();
        V lateral = ortho(u, hips), calfSide = ortho(v, hips);
        s.loft(l.root, u, lateral, shorts,
               {{-5, 7.8, 9},
                {0, 9.4, 11.6},
                {7, 9.7, 11.9},
                {12, 9.5, 11.3},
                {21, 9, 10},
                {23, 9.1, 9.9},
                {24, 8.8, 9.7},
                {24.1, 0, 0}});
        V seam = l.root + lateral * (9.25 * k);
        s.rod(seam + u * 7, seam + u * 22.2, .7, trim, 6);
        s.rod(seam + u * 17, seam + u * 21, .76, blue, 6);
        double h = (l.bend - l.root).length(), d = (l.end - l.bend).length();
        s.loft(
            l.root, u, lateral, skin,
            {{17, 8, 8.8}, {24, 8, 8.8}, {30, 7.1, 7.7}, {36, 6.6, 6.6}, {h - 4, 5.2, 5.8}, {h, 5.1, 5.1}});
        s.ball(l.bend, 5.35, skin);
        s.loft(l.bend, v, calfSide, skin,
               {{0, 5.1, 5.2},
                {5, 5.4, 5.8},
                {12, 6.35, 7.2, 1.2},
                {17, 5.7, 6.7, 1.6},
                {24, 4.6, 5.4, 1.1},
                {d - 9, 3.2, 3.8, .4},
                {d - 2, 3.3, 3.6},
                {d, 3.4, 3.7}});
        V f = l.foot.unit(), n = ortho(f, l.soleUp), b = n.cross(f);
        if (swimming) {
            s.ball(l.end, 3.9, skin);
            s.loft(l.end - f * 4 - n * 2, f, b, skin,
                   {{0, 1, 2}, {2, 3.1, 4}, {5, 3.6, 5}, {11, 3.6, 3, 1},
                    {16, 4.7, 2.7, 1.8}, {20, 4.5, 2, 2}, {22, 2, 1, 2}, {23, 0, 0, 2}});
            return;
        }
        s.rod(l.end - v * 6, l.end, 3.85, trim);
        s.loft(l.end, n, b, trim,
               {{-7, 5.3, 12.8, 6.3},
                {-5, 5.4, 13.2, 6.5},
                {-3, 5.4, 12.8, 6},
                {-1, 5.1, 9.4, 2.7},
                {2.5, 4.7, 6.3, .2},
                {4, 4.3, 5.8},
                {4.2, 0, 0}});
        s.loft(l.end, n, b, sole,
               {{-9, 0, 0, 6},
                {-9, 5.2, 12.6, 6},
                {-8.3, 5.6, 13.5, 6.3},
                {-6.5, 5.6, 13.3, 6.3},
                {-6.3, 0, 0, 6}});
        s.rod(l.end - n * 4 + b * (5.2 * k) - f * 3, l.end - n * 4 + b * (5.4 * k) + f * 3, .85, blue);
    }
    void draw() {
        if (s.inspect) s.inspect(*this);
        for (double k : sides) {
            const auto& a = arm(k);
            const auto& l = leg(k);
            s.joints.push_back({a.root, 0});
            s.joints.push_back({a.bend, upper});
            if (a.wrist.length() > 0) {
                s.joints.push_back({a.wrist, 25});
                s.joints.push_back({a.end, 8});
            } else
                s.joints.push_back({a.end, lower});
            s.joints.push_back({l.root, 0});
            s.joints.push_back({l.bend, thigh});
            s.joints.push_back({l.end, shin});
        }
        torso();
        for (double k : sides) {
            drawLeg(leg(k), k);
            drawArm(arm(k), k);
        }
    }
};

void dumbbell(Scene& s, V p, V axis = Y, double r = 7.6) {
    axis = axis.unit();
    s.rod(p - axis * 15, p + axis * 15, 1.65, chrome);
    for (double k : Athlete::sides) {
        s.rod(p + axis * (8 * k), p + axis * (14.5 * k), r, blue, 10);
        s.rod(p + axis * (14 * k), p + axis * (14.8 * k), r * .61, blue, 10);
        s.rod(p + axis * (14.8 * k), p + axis * (15.3 * k), r * .27, steel);
    }
}

void barbell(Scene& s, V p, double half = 72, double r = 17) {
    s.rod(p - Y * (half + 11), p + Y * (half + 11), 1.65, chrome);
    for (double k : Athlete::sides) {
        V a = p + Y * (half * k);
        s.rod(a - Y * (k * 3), a + Y * (k * 3), r, blue, 32);
        s.rod(a + Y * (k * 3), a + Y * (k * 3.6), r * .82, blue, 32);
        s.rod(a - Y * (k * 6), a + Y * (k * 10), 3.2, steel);
        s.rod(a + Y * (k * 10), a + Y * (k * 11.2), 2.6, chrome);
    }
}
void bench(Scene& s, V a, V b, double width = 31) {
    V line = (b - a).unit(), normal = line.cross(Y);
    if (normal.z < 0) normal = -normal;
    s.beam(a - normal * 3.5, b - normal * 3.5, width, pad, 7);
    s.beam(a - normal * 9, b - normal * 9, 6, steel, 4);
    for (double u : {.16, .85}) {
        V top = mix(a, b, u) - normal * 8, foot = {top.x, top.y, 2.5};
        s.beam(foot, top, 5);
        s.beam(foot - Y * 20, foot + Y * 20, 5, steel, 5, X);
    }
}
void chair(Scene& s, double front, double height, double facing) {
    double back = front - 41 * facing;
    s.box({front - 22 * facing, 0, height - 2}, {44, 61, 4}, pad);
    double top = height + (facing < 0 ? 24 : 38);
    s.box({back, 0, top - 6}, {4, 60, 12}, steel);
    for (double side : Athlete::sides) {
        double y = side * 27;
        s.beam({back, y, 0}, {back, y, top}, 5);
        s.beam({front - 3 * facing, y, 0}, {front - 3 * facing, y, height - 3}, 5);
        s.beam({back, y, 14}, {front - 3 * facing, y, 14}, 4);
    }
}
void pulley(Scene& s, V p, double lift, double height = 177) {
    s.box(p + Z * 3, {35, 24, 6}, steel);
    s.box(p + Z * 5 + X * 3, {13, 23, 6}, pad);
    for (double k : Athlete::sides)
        s.rod(p + Y * (9 * k), p + Y * (9 * k) + Z * height, 1.65, steel);
    s.box(p + Z * (height - 1), {10, 22, 4}, trim);
    s.box(p + Z * (21 + lift), {14, 22, 24}, pad);
    s.box(p + Z * (34 + lift), {14, 22, 3}, blue);
}
