// A closed, periodic curve through one stride. Each foot is half a cycle apart.
template <size_t N> V loop(const V (&points)[N], double t) {
    t = cycle(t) * N;
    int i = int(t);
    double u = t - i;
    V a = points[(i + N - 1) % N], b = points[i], c = points[(i + 1) % N], d = points[(i + 2) % N];
    return b + ((c - a) + ((a * 2 - b * 5 + c * 4 - d) + (b * 3 - a - c * 3 + d) * u) * u) * (.5 * u);
}

void drawTreadmill(Scene& s, double t, bool walking) {
    s.box({-4, 0, -6}, {180, 62, 12}, pad);
    // Keep the belt aligned with the feet in the stance phase and across the loop.
    double travel = cycle(t * (walking ? 4 : 6));
    for (int i = 0; i < 5; ++i)
        s.box({82 - (i + travel) * 34, 0, .1}, {2, 60, .2}, trim);
    for (double k : Athlete::sides) {
        s.box({-4, k * 34, -5}, {184, 6, 13}, steel);
        s.beam({90, k * 34, -6}, {72, k * 34, 117}, 6);
        s.beam({75, k * 34, 99}, {42, k * 34, 96}, 5, blue);
    }
    s.box({72, 0, 118}, {16, 75, 7}, pad);
    s.box({76, 0, 130}, {29, 49, 5}, trim, ahead(57));
    s.box({73.5, 0, 132}, {23, 42, 1.8}, blue, ahead(57));
}

void gait() {
    // Keys are horizontal position, foot clearance, and pitch of the shoe.
    static constexpr V walk[] = {{34, 0, 18},     {22.67, 0, 4}, {11.33, 0, 0}, {0, 0, 0},
                                 {-11.33, 0, -1}, {-22.67, 0, -7}, {-34, 0, -26}, {-37, 1, -52},
                                 {-27, 6, -42},   {-8, 6, -14}, {13, 4, 0}, {30, 3, 13}};
    static constexpr V run[] = {{20, 0, 6},     {3, 0, 0},     {-14, 0, -6},   {-31, 0, -22},
                                {-42, 1, -48},  {-49, 9, -69}, {-49, 21, -72}, {-35, 33, -68},
                                {-12, 38, -57}, {11, 33, -35}, {29, 21, -13},  {30, 9, 5}};
    static constexpr V inPlace[] = {{-5, 0, -9},  {-5, 0, -6},   {-5, 0, 0},     {-5, 0, -12},
                                    {-8, 2, -26}, {-19, 7, -45}, {-18, 14, -53}, {-9, 20, -42},
                                    {1, 21, -24}, {12, 17, -16}, {15, 11, -11},  {7, 5, -8}};
    static constexpr V knees[] = {{-4, 0, -11}, {-4, 0, -5},  {-4, 0, -12}, {-4, 1, -24},
                                  {-9, 9, -45}, {0, 23, -42}, {16, 32, -28}, {33, 37, -12},
                                  {43, 42, -8}, {39, 33, -5}, {25, 16, -3},  {9, 5, -7}};
    for (string key : {"walking", "lightJog", "cardioRun", "treadmillWalk", "treadmillRun", "jogInPlace",
                       "highKnees", "farmerCarry", "zercherCarry"}) {
        bool treadmill = key == "treadmillRun" || key == "treadmillWalk";
        bool zercher = key == "zercherCarry", carry = zercher || key == "farmerCarry",
             stroll = key == "walking" || key == "treadmillWalk" || carry, high = key == "highKnees";
        bool place = key == "jogInPlace" || high, runFast = key == "cardioRun" || key == "treadmillRun";
        add(key, stroll ? 36 : runFast || high ? 32 : 30,
            stroll ? 4 : runFast || high ? 3 : 4,
            stroll ? .04 : .15, [=](Scene& s, double t) {
                s.view(carry ? 45 : (place || treadmill) ? 31 : 21, treadmill ? 13 : 7);
                if (treadmill) drawTreadmill(s, t, stroll);
                V foot[2];
                double hipZ = stroll  ? 94.7 - 2 * cs(720 * t)
                              : place ? 98 - 3.2 * cs(720 * (t - .11))
                                      : 95 - 3.4 * cs(720 * (t - .13));
                for (double k : Athlete::sides) {
                    double f = cycle(t + (k < 0 ? .5 : 0));
                    V step = stroll  ? loop(walk, f)
                             : high  ? loop(knees, f)
                             : place ? loop(inPlace, f)
                                     : loop(run, f);
                    double x = step.x * (runFast || stroll || place ? 1 : .76), a = step.z;
                    // During stance the contact point moves with the belt, even as the heel rolls up.
                    double contact = 1 - ramp(stroll ? .50 : .25, stroll ? .58 : .42, f) + ramp(.92, 1, f);
                    double edge = a > 0 ? -6.6 : 19.;
                    double flat = place ? (high ? -4 : -5)
                                        : stroll ? 34 - 136 * f : (20 - 204 * f) * (runFast ? 1 : .76);
                    if (f < (stroll ? .5 : .25)) x = flat;
                    x += (edge * (1 - cs(a)) - 9 * sn(a)) * contact;
                    double z = 9 * cs(a) - edge * sn(a) +
                               max(0., step.y) * (place || runFast ? 1 : .73);
                    foot[k > 0] = {x, z, a};
                    hipZ = min(hipZ, z + sqrt(87.9 * 87.9 - x * x - 9));
                }
                double swing = cos(tau * (t + (place ? .34 : stroll ? .025 : .15)));
                Athlete h(s, {0, 0, hipZ},
                          up(stroll    ? 3
                             : place   ? 5
                             : runFast ? 12
                                       : 8),
                          Y.rotate(Z, (zercher ? 0
                                       : carry ? 3
                                               : 7) *
                                          swing));
                for (double k : Athlete::sides) {
                    V step = foot[k > 0];
                    h.plant(k, {step.x, k * (carry ? 12. : 9.), step.y}, X, ahead(step.z), up(-step.z));
                    double a = k * swing;
                    if (zercher) {
                        h.poseArm(k, ahead(-59), ahead(61) - Y * (.64 * k), X);
                        V center = h.arm(k).bend + X * 1 + Z * 6;
                        if (k < 0) barbell(s, center - Y * center.y, 68, 16);
                    } else if (carry) {
                        V hand = h.poseArm(k, -Z + Y * (.3 * k) + X * (a * .03), -Z, X);
                        dumbbell(s, hand, X, 11);
                    } else if (stroll) {
                        h.poseArm(k, ahead(-96 - 21 * a) + Y * (k * .12), ahead(-78 - 22 * a), X, true);
                    } else {
                        double arc = runFast || high ? 42 : 27;
                        h.poseArm(k, ahead(-107 - arc * a) + Y * (k * .19), ahead(1 - arc * a), X);
                    }
                }
                h.draw();
            });
    }
    add("stairs", 32, 6, .26, [](Scene& s, double t) {
        s.view(23);
        double f = cycle(t * 2);
        // The stairs advance exactly one tread between contacts.
        for (int i = -2; i <= 3; i++) {
            double a = double(i) - f;
            V p = {15 + 29 * a, 0, 41 + 19 * a};
            double lo = max(-42., p.x - 14.5), hi = min(91., p.x + 14.5);
            if (hi <= lo) continue;
            p.x = (lo + hi) * .5;
            s.box(p, {hi - lo, 58, 18.9}, pad);
            s.box(p + Z * 9, {hi - lo, 59, 2}, trim);
            s.box({lo + min(2.6, hi - lo) * .5, 0, p.z + 9}, {min(2.6, hi - lo), 58, 2.4}, blue);
        }
        for (double k : Athlete::sides) {
            s.beam({-49, 31 * k, 0}, {102, 31 * k, 100}, 6);
            s.beam({88, 31 * k, 90}, {55, 31 * k, 169}, 5);
            s.beam({-12, 31 * k, 132}, {55, 31 * k, 169}, 4);
        }
        Athlete h(s, {-6, 0, 125 - 3 * cs(720 * t)}, up(12));
        for (double k : Athlete::sides) {
            bool planted = (t < .5) == (k < 0);
            V step = {9 - 29 * f, k * 13, 60 - 19 * f};
            double pitch = 0;
            if (!planted) {
                // Pick the trailing foot up over the riser before passing the stance foot.
                pitch = 30 * sn(180 * f) + 12 * sn(360 * f);
                step.x += -29 + 58 * ramp(.22, .93, f);
                step.z += -19 + 23 * ramp(0, .23, f) + 21 * ramp(.22, .55, f) - 6 * ramp(.72, 1, f);
                step.z += 9 * (cs(pitch) - 1) + 19 * sn(pitch);
            }
            h.plant(k, step, X, ahead(-pitch), up(pitch));
            double a = cos(tau * t) * k;
            h.poseArm(k, ahead(-98 + 19 * a), ahead(-4 + 28 * a), X);
        }
        h.draw();
    });
}

void pedalBike(Athlete& h, V hub, V bars, double t) {
    for (double k : Athlete::sides) {
        double angle = -360 * t + (k < 0 ? 180 : 0);
        V pivot = hub + Y * (k * 14), pedal = pivot + ahead(angle) * 17;
        h.s.rod(pivot, pedal, 2, steel);
        h.s.rod(pedal - Y * 7, pedal + Y * 7, 1.5, trim);
        // Keep the ball of the foot over the spindle as the heel rises on recovery.
        double pitch = -17 + 10 * cs(angle + 26);
        V foot = ahead(pitch), normal = up(-pitch);
        h.plant(k, pedal + normal * 10.4 - foot * 12, X + Z * .15, foot, normal);
        h.reach(k, bars + Y * (23 * k), -Z - X * .5);
    }
}

void machines() {
    add("elliptical", 24, 6, 0, [](Scene& s, double t) {
        s.view(20, 8);
        V flywheel = {-65, 0, 28};
        s.rod(flywheel - Y * 13, flywheel + Y * 13, 27, pad, 40);
        s.beam({-76, 0, 4}, {89, 0, 4}, 8);
        s.beam({89, 0, 4}, {60, 0, 155}, 8);
        s.box({60, 0, 155}, {22, 32, 8}, pad, ahead(36));
        Athlete h(s, {-4, 0, 109}, up(7));
        for (double k : Athlete::sides) {
            double x = cos(tau * t) * k, z = -sin(tau * t) * k;
            V wheel = flywheel + Y * (14 * k);
            s.rod(wheel, wheel + Y * (k * 2), 22, blue, 32);
            s.rod(wheel + Y * (k * 2), wheel + Y * (k * 3), 17, trim, 32);
            V crank = wheel + Y * (k * 3) + V{20 * x, 0, 20 * z};
            V pivot = {49, 28 * k, 105}, offset = Y * (11 * k);
            V link = joint(crank, pivot - offset, -Z, 114, 85);
            V base = link + offset, lever = (pivot - base).unit();
            s.beam(crank, link, 5);
            s.rod(link, base, 2.5, steel);
            s.beam({69, 0, 105}, pivot, 4);
            s.beam(base, pivot + lever * 64, 4);
            V track = (link - crank).unit(), normal = track.cross(Y), pedal = mix(crank, link, .59);
            s.box(pedal + track * 6, {39, 17, 5}, trim, track);
            double heel = 15 * max(0., -x);
            V foot = track.rotate(Y, heel), soleUp = foot.cross(Y);
            V toe = pedal + track * 19 + normal * 2.5;
            h.plant(k, toe - foot * 19 + soleUp * 9, X, foot, soleUp);
            s.rod(pivot + lever * 34, pivot + lever * 65, 2.3, band);
            s.ball(pivot, 4.2, steel);
            h.reach(k, pivot + lever * 49, -X - Z + Y * k * .3, lever);
        }
        h.draw();
    });
    add("cycling", 22, 5, .02, [](Scene& s, double t) {
        s.view(13, 8);
        V rear = {-53, 0, 34}, front = {54, 0, 34}, crank = {-7, 0, 30}, seat = {-27, 0, 95};
        for (V center : {rear, front}) {
            for (int i = 0; i < 48; i++) {
                V a = center + ahead(i * 7.5) * 32, b = center + ahead((i + 1) * 7.5) * 32;
                s.rod(a, b, 1.95, pad, 8);
                if (i % 6 == 0) s.rod(center, center + ahead(7.5 * i - 360 * t) * 31, .54, trim, 6);
            }
            s.rod(center - Y * 4, center + Y * 4, 3, chrome);
        }
        V fork = {38, 0, 87};
        for (auto ab : std::array<std::pair<V, V>, 5>{
                 {{rear, crank}, {rear, seat}, {crank, seat}, {crank, fork}, {seat, fork}}})
            s.rod(ab.first, ab.second, 2.2, blue);
        s.rod(fork, front, 2.5, trim);
        s.box(seat + Z * 1.5, {25, 15, 4}, pad);
        V bars = {56, 0, 111};
        s.rod(fork, bars, 2, chrome);
        s.rod(bars - Y * 28, bars + Y * 28, 2, trim);
        s.rod(crank - Y * 7, crank + Y * 7, 9, steel);
        Athlete h(s, seat + Z * 15, up(42));
        h.look = up(20);
        pedalBike(h, crank, bars, t);
        h.draw();
    });
}

void cardio() {
    add("jumpingJack", 30, 4, .5, [](Scene& s, double t) {
        s.view(82, 5);
        s.groundRadius = 77;
        double f = cycle(t * 2), p = ramp(.05, .45, t) - ramp(.55, .95, t);
        double jump = clamp((f - .13) / .74);
        double w = 8 + 27 * p;
        double z = 9 + 11 * 4 * jump * (1 - jump);
        Athlete h(s, {0, 0, z + sqrt(87 * 87 - (w - 9) * (w - 9)) - 4 * (1 - sn(180 * f))});
        for (double k : Athlete::sides) {
            h.plant(k, {0, w * k, z}, X + Y * (.25 * k), X.rotate(Z, k * p * 17));
            V a = Y * (k * sn(7 + 157 * p)) - Z * cs(7 + 157 * p);
            V b = Y * (k * sn(7 + 212 * p)) - Z * cs(7 + 212 * p);
            h.poseArm(k, a, b, X, true);
        }
        h.draw();
    });
    add("jumpRope", 32, 3, .50, [](Scene& s, double t) {
        s.view(52, 10);
        s.groundRadius = 49;
        double air = clamp(1 - pow((cycle(t + .5) - .5) / .16, 2));
        double height = 95 + 10.5 * air - 2 * ramp(.12, .21, abs(t - .5)) * (1 - ramp(.25, .35, abs(t - .5)));
        double pitch = 14 * air;
        Athlete h(s, {0, 0, height});
        for (double k : Athlete::sides) {
            h.plant(k, {0, 11 * k, 9 * cs(pitch) + 19 * sn(pitch) + 6 * air}, X, ahead(-pitch), up(pitch));
            V forearm = ahead(-38) + Y * k * .58 + ahead(-90 - 360 * t) * .1;
            V hand = h.poseArm(k, -Z + Y * (k * .18) - X * .23, forearm, Y);
            s.rod(hand - Y * (k * 5), hand + Y * (k * 11), 2.1, blue);
        }
        V right = h.arm(-1).end - Y * 11, left = h.arm(1).end + Y * 11;
        for (int i = 0; i < 44; i++) {
            auto rope = [&](double u) {
                double bow = sn(180 * u);
                return mix(right, left, .5 - .5 * cs(180 * u)) +
                       ahead(-90 - 360 * t) * (108.6 * bow * (1.37 - .37 * bow * bow));
            };
            s.rod(rope(i / 44.), rope((i + 1) / 44.), .94, band, 8);
        }
        h.draw();
    });
    add("freestyleSwim", 60, 3, .19, [](Scene& s, double t) {
        s.view(17, 21);
        double roll = -25 * cs((t - .18) * 360);
        Athlete h(s, {0, 0, 0}, X, Y.rotate(X, roll), Y.rotate(X, roll * .5));
        h.look = ahead(4);
        h.swimming = true;
        for (double k : Athlete::sides) {
            double f = cycle(t + (k < 0 ? .5 : 0));
            double thigh = 184 + 7 * sn(1080 * f), calf = thigh - 6 - 6 * cs(1080 * f);
            h.poseLeg(k, ahead(thigh), ahead(calf), calf + 34);
            // Enter in line with the shoulder, set the forearm under the elbow and recover elbow first.
            static constexpr V upper[] = {
                {30, 5, -4}, {30, 6, -4}, {26, 14, -9}, {19, 22, -11},
                {6, 23, -19}, {-9, 21, -21}, {-22, 15, -16}, {-29, 9, -7},
                {-29, 7, 9}, {-24, 17, 14}, {-17, 20, 19}, {-10, 22, 20},
                {1, 23, 20}, {13, 21, 19}, {23, 16, 14}, {29, 9, 7}};
            static constexpr V forearm[] = {
                {32, -2, -5}, {30, -2, -10}, {20, -5, -25}, {4, -10, -30},
                {-2, -14, -29}, {-10, -13, -26}, {-22, -9, -22}, {-30, -6, -10},
                {-31, -3, -9}, {-28, 3, -14}, {-21, 9, -22}, {-9, 14, -26},
                {9, 17, -23}, {23, 7, -21}, {29, -9, -11}, {30, -7, -9}};
            V arm = loop(upper, f), lower = loop(forearm, f);
            arm.y *= k;
            lower.y *= k;
            h.poseArm(k, arm, lower, Y, true);
        }
        h.draw();
        for (int i = 0; i < 3; i++)
            for (int j = 0; j < 9; j++) {
                double x = -110 + j * 27 + 6 * i;
                V a = {x, -24. - i * 4., 5. - i * 5.};
                s.rod(a, a + X * (11 + 5 * cs(t * 720 + j * 50)), .78, blue, 6);
            }
    });
}

// Segment-weighted estimate for the flight path of the tucked athlete.
V balancePoint(const Athlete& h) {
    V mass = mix(h.hip, h.shoulders, .5) * .497 + (h.shoulders + h.look * 18) * .081;
    for (const auto& a : h.arms)
        mass = mass + mix(a.root, a.bend, .436) * .028 + mix(a.bend, a.end, .49) * .022;
    for (const auto& l : h.legs)
        mass = mass + mix(l.root, l.bend, .434) * .1 + mix(l.bend, l.end, .433) * .0465 + l.end * .0145;
    return mass;
}

Athlete tuckPose(Scene& s, double t) {
    double load = ramp(.03, .17, t) - ramp(.17, .30, t) + ramp(.674, .797, t) - ramp(.797, .97, t);
    double f = clamp((t - .30) / .4), tuck = ramp(.035, .39, f) - ramp(.60, .98, f);
    double turn = -360 * (.3 * f + .7 * ease(f));
    double heel = 14 * (ramp(.26, .30, t) - ramp(.30, .39, t) + ramp(.63, .70, t) - ramp(.70, .75, t));
    V ankle = X * 19 - ahead(-heel) * 19 + up(heel) * 9;
    V hip = ankle + V{-19 * load, 0, 87.4 - 32 * load};
    Athlete h(s, hip, up(turn + load * 29 + tuck * 20));
    h.look = up(turn + load * 17 + tuck * 39);
    h.curve = -4 * tuck;
    double swing = mix(-85. - 46 * load, 83., ramp(.17, .30, t));
    double open = mix(swing, 24., ramp(.56, .69, t));
    double arms = mix(open, -85., ramp(.72, .96, t)) - 72 * tuck;
    for (double k : Athlete::sides) {
        if (t > .30 && t < .70) {
            double land = 12 * ramp(.79, 1, f);
            V thigh = up(174 - 110 * tuck - land + turn), shin = up(186 + 11 * tuck + land + turn);
            h.poseLeg(k, thigh, shin, -turn - heel - 27 * tuck);
        } else
            h.plant(k, ankle + Y * (13 * k), X, ahead(-heel), up(heel));
        V hand = h.arm(k).root + ahead(arms - turn) * 62.6;
        V offset = mix(hand, h.leg(k).bend + Y * (8 * k), tuck) - h.arm(k).root;
        h.reach(k, h.arm(k).root + offset.unit() * min(62.6, offset.length()), Y * k - h.axis, Y, true);
    }
    return h;
}

void cardioExtras() {
    add("cardioBike", 22, 5, 0, [](Scene& s, double t) {
        s.view(21);
        V seat = {-20, 0, 93}, hub = {0, 0, 28}, bars = {53, 0, 113}, wheel = {50, 0, 30};
        s.beam({-46, 0, 4}, {74, 0, 4}, 8);
        s.beam({-31, 0, 4}, seat, 7);
        s.beam({63, 0, 4}, bars, 6);
        s.beam({-28, 0, 44}, {52, 0, 74}, 8);
        s.rod(wheel - Y * 8, wheel + Y * 8, 24, blue, 32);
        s.rod(hub - Y * 9, hub + Y * 9, 15, trim, 28);
        s.rod(bars - Y * 31, bars + Y * 31, 2, trim);
        s.box(seat, {25, 21, 6}, pad);
        Athlete h(s, seat + Z * 15, up(32));
        h.look = up(13);
        pedalBike(h, hub, bars, t);
        for (double k : Athlete::sides)
            s.beam({k * 47, 0, 4}, {k * 47, k * 32, 4}, 6, steel, 6, X);
        h.draw();
    });
    add("cardioRow", 32, 8, .16, [](Scene& s, double t) {
        s.view(9, 12);
        double legs = ramp(0, .27, t) - ramp(.65, 1, t);
        double swing = ramp(.15, .31, t) - ramp(.51, .68, t);
        double pull = ramp(.24, .38, t) - ramp(.39, .55, t);
        V hip = {-39 - 46.25 * legs, 0, 48}, hub = {73, 0, 43};
        Athlete h(s, hip, up(19 - 31 * swing));
        h.look = up(8 - 17 * swing);
        s.beam({-115, 0, 28}, {74, 0, 28}, 8);
        for (double x : {-107., 70.}) {
            s.beam({x, 0, 29}, {x, 0, 3}, 7);
            s.beam({x, -19, 3}, {x, 19, 3}, 6, steel, 6, X);
        }
        s.box(hip - Z * 13, {29, 43, 6}, pad);
        s.rod(hub - Y * 11, hub + Y * 11, 29, pad, 40);
        s.rod(hub - Y * 12, hub + Y * 12, 23, blue, 36);
        s.rod(hub - Y * 13, hub + Y * 13, 18, steel, 32);
        V handle = h.shoulders + V{60 - 45 * pull, 0, -18 - 4 * pull};
        s.rod(handle - Y * 28, handle + Y * 28, 2, trim);
        s.rod(handle, {69, 0, 72}, 1.1, chrome);
        for (double k : Athlete::sides) {
            V base = {0, 14 * k, 29}, plate = ahead(45), normal = up(-45);
            V toe = base + plate * 18 - normal * 9;
            double pitch = 45 - 18 * (1 - ramp(0, .62, legs));
            V ankle = toe - ahead(pitch) * 18 + up(-pitch) * 9;
            h.plant(k, ankle, Z + X * .3, ahead(pitch), up(-pitch));
            V mount = base - normal * 11;
            s.beam(mount - plate * 12, mount + plate * 24, 17, trim, 4);
            s.rod(mount, {mount.x, 0, 28}, 2, steel);
            h.reach(k, handle + Y * (k * 21), -X - Z * .7 + Y * (k * .22));
        }
        h.draw();
    });
    add("backTuck", 80, 4, .49, [](Scene& s, double t) {
        s.view(16, 6);
        s.groundRadius = 42;
        Athlete h = tuckPose(s, t);
        if (t > .30 && t < .70) {
            // The center of mass follows one parabola even as the legs fold and open.
            double f = (t - .30) / .4;
            V from = balancePoint(tuckPose(s, .30)), to = balancePoint(tuckPose(s, .70));
            V shift = mix(from, to, f) + Z * (4 * f * (1 - f) * 56) - balancePoint(h);
            h.hip = h.hip + shift;
            h.shoulders = h.shoulders + shift;
            for (double k : Athlete::sides)
                for (auto limb : {&h.leg(k), &h.arm(k)}) {
                    limb->root = limb->root + shift;
                    limb->bend = limb->bend + shift;
                    limb->end = limb->end + shift;
                }
        }
        h.draw();
    });
}
