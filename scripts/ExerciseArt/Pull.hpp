void rows() {
    for (string key : {"seatedCableRow", "machineRow", "bandRow"}) {
        bool cable = key == "seatedCableRow", bandRow = key == "bandRow";
        add(key, 24, 9, .34, [=](Scene& s, double t) {
            s.view(28, 11);
            double p = wave(t);
            Athlete h(s, {0, 0, bandRow ? 92. : cable ? 39. : 57.}, up(bandRow ? 5 : cable ? 6 - 10 * p : 6));
            V target = h.shoulders + V{60.8 - 45 * p, 0, -13 - 7 * p};
            if (cable) {
                bench(s, {-19, 0, 27}, {37, 0, 27});
                pulley(s, {128, 0, 0}, p * 35, 130);
                s.rod({128, 0, 74}, target + X * 6, 1, chrome);
            } else if (!bandRow) {
                bench(s, {-18, 0, 45}, {30, 0, 45});
                s.beam({17, 0, 61}, {19, 0, 113}, 19, pad, 6);
                s.beam({17, 0, 68}, {17, 0, 2}, 6);
            }
            for (double k : Athlete::sides) {
                V hand = target + Y * (k * (cable ? 11 : 27));
                if (cable) {
                    V foot = {73, 16 * k, 25};
                    h.plant(k, foot, Z + X, up(26), -X);
                    s.beam(foot + X * 1 - Z * 21, foot + X * 22 + Z * 20, 18, pad, 5);
                    s.beam({45, k * 16, 3}, {124, k * 16, 3}, 6);
                    s.rod(target + X * 6, hand + Z * 7, 1.5, steel);
                } else if (bandRow) {
                    h.plant(k, {21 * k, 14 * k, 9});
                    V anchor = {110, k * 18, 133};
                    s.beam(anchor - Z * 133, anchor + Z * 8, 6);
                    s.rod(anchor, hand, 1.2, band);
                } else {
                    h.plant(k, {52, k * 21, 9}, Z + X);
                    V pivot = {34, 42 * k, 9};
                    V handle = pivot + ahead(69.5 + 32.5 * p) * 87;
                    s.beam(pivot - X * 52, pivot + X * 38, 8);
                    s.beam(pivot, handle, 5);
                    s.rod(pivot, pivot + Y * (k * 6), 7, blue);
                    hand = handle - Y * (k * 15);
                    s.rod(handle, hand, 2, steel);
                }
                s.rod(hand - Z * 8, hand + Z * 8, 1.85, blue);
                h.reach(k, hand, -X - Z * .55 + Y * (k * .33), Z);
            }
            h.draw();
        });
    }
    for (string key : {"dumbbellRow", "singleArmRow"}) {
        bool benchRow = key == "dumbbellRow";
        add(key, 24, 9, .34, [=](Scene& s, double t) {
            s.view(30, 14);
            V hip = benchRow ? V{0, 0, 91} : V{0, 0, 80};
            Athlete h(s, hip, up(benchRow ? 75 : 57));
            double p = wave(t);
            if (benchRow) {
                bench(s, {-36, 18, 42}, {80, 18, 42}, 29);
                h.plant(-1, {-15, -26, 9});
                h.poseLeg(1, -Z, ahead(178), ahead(-108), X);
                h.reach(1, {61, 20, 46}, Y - X * .3, Y, true);
            } else {
                h.plant(-1, {-41, -18, 17.3}, X, ahead(-31), up(31));
                h.plant(1, {45, 16, 9});
                h.reach(1, h.leg(1).bend + Z * 8, Y - X, Y, true);
            }
            h.arm(1).palm = benchRow ? X : ahead(-35);
            V hand = h.arm(-1).root + V{1 - 28 * p, -6, -62.55 + 37.55 * p};
            h.reach(-1, hand, -X - Z * .35 - Y * .13, X);
            dumbbell(s, hand, X);
            h.draw();
        });
    }
    for (string key : {"cableLateralRaise", "shoulderAbduction"}) {
        bool cable = key == "cableLateralRaise";
        add(key, 24, 9, .46, [=](Scene& s, double t) {
            s.view(cable ? 65 : 80, 9);
            double p = wave(t);
            Athlete h(s, {0, 0, 96.5});
            h.stance();
            V dir = -Z * cs(4 + 83 * p) - Y * sn(4 + 83 * p) + X * (cable ? .20 : 0);
            V hand = h.poseArm(-1, dir, dir + X * .22, X, !cable);
            if (cable) {
                V anchor = {24, 67, 13};
                pulley(s, {24, 67, 0}, p * 50);
                s.rod(anchor, hand, .97, chrome);
                s.rod(hand - X * 8, hand + X * 8, 2, blue);
                h.reach(1, {19, 60, 130}, -Z - X, Z);
                s.rod({19, 60, 117}, {19, 60, 143}, 2, steel);
            } else
                h.poseArm(1, -Z + Y * .1, -Z + Y * .1, X, true);
            h.draw();
        });
    }
}

void curls() {
    for (string key : {"bicepCurl", "preacherCurl", "hammerCurl", "reverseCurl", "ezBarCurl", "barbellCurl",
                       "cableCurl", "machineCurl"}) {
        bool hammer = key == "hammerCurl", cable = key == "cableCurl", machine = key == "machineCurl";
        bool preacher = key == "preacherCurl", db = key == "bicepCurl", seated = machine || preacher;
        bool reverse = key == "reverseCurl", ez = key == "ezBarCurl";
        add(key, 24, 9, .32, [=](Scene& s, double t) {
            s.view(hammer ? 37 : ez ? 69 : reverse ? 56 : 42, 12);
            double p = wave(t);
            Athlete h(s, {0, 0, seated ? 57. : 96.5}, up(seated ? 12 : 0));
            if (seated) {
                bench(s, {-18, 0, 45}, {23, 0, 45});
                s.beam({13, 0, 95}, {33, 0, 76}, 56, pad, 8);
                s.beam({27, 0, 82}, {32, 0, 3}, 6);
            } else
                h.stance();
            V mid;
            for (double k : Athlete::sides) {
                double start = seated ? -40 : hammer ? -79 : db ? -65 : -74;
                double a = mix(start, seated ? 103. : reverse ? 53. : 63., p);
                V arm = seated ? ahead(-43) + Y * (k * .17)
                               : ahead(hammer ? -86 + 5 * p : db ? -76 : -79) + Y * (k * .15);
                V forearm = ahead(a) + Y * (hammer ? .11 * k : 0);
                V grip = hammer ? ahead(a + 90) : ez ? Y + ahead(a + 90) * (.52 * k) : reverse ? -Y : Y;
                V hand = h.poseArm(k, arm, forearm, grip);
                mid = hand - Y * hand.y;
                if (hammer || db) dumbbell(s, hand, grip);
                if (ez) {
                    V rise = ahead(a + 90), side = Y * k;
                    V inner = hand - grip * (7 * k), outer = hand + grip * (7 * k);
                    V sleeve = mid + side * 40;
                    V center = mid + rise * 1.6;
                    s.rod(center, center + side * 9, 1.8, chrome);
                    s.rod(center + side * 9, inner, 1.8, chrome);
                    s.rod(inner, outer, 1.85, chrome);
                    s.rod(outer, sleeve, 1.8, chrome);
                    s.rod(sleeve, sleeve + side * 16, 2.7, steel);
                    s.rod(sleeve + side * 3, sleeve + side * 9, 12, blue, 28);
                }
                if (reverse) {
                    V wrist = hand - forearm * 6;
                    s.rod(wrist - forearm * 3, wrist, 3.55, pad);
                    s.oval(hand + ahead(a + 90) * 3, forearm, 5, 4.2, 1.8, trim);
                }
                if (seated) h.plant(k, {40, 23 * k, 9}, X + Z);
                if (machine) {
                    V pivot = h.arm(k).bend + Y * (k * 16), end = hand + Y * (16 * k);
                    s.beam(pivot, end, 4);
                    s.rod(pivot, pivot + Y * (4 * k), 6, blue);
                    s.rod(end, hand - Y * (7 * k), 1.9, blue);
                    s.beam(pivot - Z * 4, {pivot.x, pivot.y, 2}, 5);
                }
            }
            if (cable) {
                pulley(s, {90, 0, 0}, 35 * p);
                s.rod({90, 0, 10}, mid, 1, chrome);
                s.rod(mid - Y * 32, mid + Y * 32, 2.1, blue);
            } else if (!hammer && !machine && !ez && !db)
                barbell(s, mid, 49, 11);
            h.draw();
        });
    }
    for (bool reverse : {false, true})
        add(reverse ? "reverseWristCurl" : "wristCurl", 20, 10, .4, [=](Scene& s, double t) {
            s.view(reverse ? 19 : 23, reverse ? 17 : 3);
            Athlete h(s, {0, 0, 57}, up(47));
            bench(s, {-24, 0, 45}, {25, 0, 45});
            for (double k : Athlete::sides) {
                h.plant(k, {47, k * 22, 9}, X + Z);
                V elbow = h.arm(k).root + ahead(-104) * 31, wrist = elbow + ahead(-6) * 25;
                V direction = ahead(reverse ? -41 + 89 * wave(t) : -53 + 117 * wave(t));
                V hand = wrist + direction * 8;
                V palm = direction.cross(Y) * (reverse ? -1 : 1);
                auto& arm = h.arm(k);
                arm.bend = elbow;
                arm.end = hand;
                arm.wrist = wrist;
                arm.grip = reverse ? -Y : Y;
                s.rod(wrist, hand, 3.2, skin);
                s.rod(wrist - X * 3.4, wrist + X * .3, 3.7, trim);
                s.oval(hand - palm * 3.4, direction, 5.2, 4.9, 1.9, trim);
                s.rod(hand - palm * 5.2 - Y * 3, hand - palm * 5.2 + Y * 3, .6, blue);
                dumbbell(s, hand, Y, 5.6);
            }
            h.draw();
        });
}

void ropeWork() {
    for (string key : {"tricepPushdown", "ropePushdown", "cableOverheadExtension"}) {
        bool overhead = key == "cableOverheadExtension", bar = key == "tricepPushdown";
        add(key, 24, 9, .34, [=](Scene& s, double t) {
            double p = wave(t);
            s.view(32, 9);
            double x = overhead ? -89 : 94;
            pulley(s, {x, 0, 0}, 38 * p, 208);
            V pulleyTop = {x, 0, overhead ? 186. : 204.};
            s.ball(pulleyTop, 4, blue);
            Athlete h(s, {0, 0, overhead ? 91. : 96.4}, up(overhead ? 26 : 9));
            V hands;
            for (double k : Athlete::sides) {
                if (overhead)
                    h.plant(k, {k * 25, 16 * k, 9});
                else
                    h.plant(k, {0, 15 * k, 9});
                V bicep = overhead ? up(58) : ahead(-80) + Y * (k * .07);
                V forearm = overhead ? up(-68 + p * 123)
                                     : ahead(23 - 105 * p) + Y * (k * (bar ? -.12 : p * .42 - .36));
                hands = h.poseArm(k, bicep, forearm, bar ? Y : X);
            }
            if (bar) {
                V mid = hands - Y * hands.y;
                s.rod(pulleyTop, mid, 1, chrome);
                s.rod(mid - Y * 29, mid + Y * 29, 2.1, blue);
                h.draw();
                return;
            }
            V join = hands - Y * hands.y +
                     (pulleyTop - (hands - Y * hands.y)).unit() * sqrt(38 * 38 - hands.y * hands.y);
            s.rod(pulleyTop, join, 1, chrome);
            for (double k : Athlete::sides) {
                V hand = h.arm(k).end;
                h.arm(k).grip = hand - join;
                s.rod(join, hand, 1.7, blue);
                s.ball(hand + (hand - join).unit() * 5, 3.7, blue);
            }
            h.draw();
        });
    }
}

void armWork() {
    add("concentrationCurl", 24, 10, .34, [](Scene& s, double t) {
        s.view(79, 10);
        bench(s, {-26, 0, 45}, {19, 0, 45}, 45);
        Athlete h(s, {0, 0, 57}, up(62));
        h.look = up(52);
        for (double k : Athlete::sides)
            h.plant(k, {36, 47 * k, 9}, X + Z + Y * (.28 * k), X.rotate(Z, 27 * k));
        h.reach(1, h.leg(1).bend + Z * 8, -X + Y, Y, true);
        h.arm(1).palm = ahead(-20);
        // Brace the upper arm inside the thigh and swing in one plane across the body.
        V grip = Y.rotate(Z, 15);
        V forearm = ahead(-86 + 121 * wave(t)).rotate(Z, 15);
        V hand = h.poseArm(-1, ahead(-101) - Y * .10, forearm, grip);
        dumbbell(s, hand, grip);
        h.draw();
    });
    add("tricepExtension", 24, 9, .04, [](Scene& s, double t) {
        s.view(22, 9);
        Athlete h(s, {0, 0, 96.5});
        h.stance();
        V axis = ahead(209 - 109 * wave(t)), center;
        for (double k : Athlete::sides) {
            V arm = up(-7) - Y * (k * .22);
            V forearm = (axis - Y * (k * .32)).unit();
            V hand = h.poseArm(k, arm, forearm, axis);
            center = hand - Y * hand.y;
        }
        dumbbell(s, center - axis * 5, axis, 9);
        h.draw();
    });
    for (string key : {"frontRaise", "lateralRaise", "uprightRow", "shrug"}) {
        bool front = key == "frontRaise", lateral = key == "lateralRaise", shrug = key == "shrug";
        add(key, 24, 9, .45, [=](Scene& s, double t) {
            double p = wave(t);
            s.view(front ? 27 : lateral ? 73 : 57, 11);
            Athlete h(s, {0, 0, 96.5});
            h.stance();
            V bar = h.shoulders + V{15 + 2 * sn(p * 180), 0, -60 + 38 * p};
            if (key == "uprightRow") barbell(s, bar, 59, 12);
            for (double k : Athlete::sides) {
                if (front) {
                    V arm = ahead(-76 + 72 * p) + Y * (k * .22);
                    V hand = h.poseArm(k, arm, ahead(-66 + 70 * p), Y);
                    dumbbell(s, hand, Y);
                } else if (lateral) {
                    V upper = -Z * cs(7 + 83 * p) + Y * (k * sn(7 + 83 * p));
                    V hand = h.poseArm(k, upper, upper + X * .34, X);
                    dumbbell(s, hand, X);
                } else if (shrug) {
                    h.arm(k).root = h.arm(k).root + Z * (7.5 * p);
                    V hand = h.poseArm(k, -Z + Y * (.27 * k), -Z, X);
                    dumbbell(s, hand, X, 9.3);
                } else {
                    h.reach(k, bar + Y * (k * 30), Y * k + Z * .38 - X * .14);
                }
            }
            h.draw();
        });
    }
}

void backWork() {
    for (string key : {"row", "chestSupportedRow", "tBarRow", "reverseFly"}) {
        bool chest = key == "chestSupportedRow", tBar = key == "tBarRow", fly = key == "reverseFly";
        add(key, 24, 9, .44, [=](Scene& s, double t) {
            s.view(fly ? 61 : chest ? 26 : tBar ? -25 : 30, fly ? 31 : 12);
            double p = wave(t);
            V hip = chest ? V{0, 0, 69} : V{-23, 0, 85};
            Athlete h(s, hip, up(chest ? 49 : fly ? 72 : 62));
            h.look = up(chest ? 41 : fly ? 64 : 53);
            if (chest) {
                V base = hip + h.front * 12;
                bench(s, base - h.axis * 16, base + h.axis * 56);
            }
            double hang = chest ? 62.15 : 61.65;
            V bar = h.shoulders + V{3 - 20 * p, 0, -hang + (hang - 24) * p};
            V grip = chest ? X : Y;
            if (key == "row") barbell(s, bar, 71, 16);
            if (tBar) {
                V pivot = {-116, 0, 7};
                grip = ahead(12.1 + 15.3 * p);
                V shaft = pivot + grip * 149;
                bar = shaft + grip.cross(Y) * 10;
                s.box(pivot - Z * 3, {30, 30, 7}, pad);
                s.ball(pivot, 5, steel);
                s.rod(pivot, shaft + grip * 48, 2, chrome);
                s.rod(shaft + grip * 34, shaft + grip * 41, 13, blue, 28);
                s.rod(shaft, bar, 2, steel);
                s.rod(bar - Y * 15, bar + Y * 15, 2, steel);
            }
            for (double k : Athlete::sides) {
                if (chest)
                    h.plant(k, {-66, k * 17, 19.7}, X, ahead(-44), up(44));
                else
                    h.plant(k, {0, k * (tBar ? 25. : 17.), 9}, X);
                if (fly) {
                    double angle = 5 + 78 * p;
                    V u = -Z * cs(angle) + Y * (k * sn(angle));
                    V hand = h.poseArm(k, u - h.axis * .1, u + h.axis * .24, X);
                    dumbbell(s, hand, X);
                } else {
                    V hand = bar + Y * (k * (chest ? 29 : tBar ? 15 : 32));
                    if (chest) dumbbell(s, hand, X);
                    if (tBar) s.rod(hand - grip * 9, hand + grip * 9, 2, blue);
                    h.reach(k, hand, -X - Z * .46 + Y * ((tBar ? .1 : .62) * k), grip);
                }
            }
            h.draw();
        });
    }
    add("latPulldown", 26, 9, .38, [](Scene& s, double t) {
        s.view(47, 9);
        double p = wave(t);
        Athlete h(s, {0, 0, 57}, up(-3 - 10 * p));
        pulley(s, {76, 0, 0}, p * 39, 209);
        bench(s, {-19, 0, 45}, {35, 0, 45});
        V top = {12, 0, 208}, bar = {12 - 9 * ramp(.55, 1, p), 0, 169.9 - 64 * p};
        s.beam({76, 0, 208}, top, 5);
        s.ball(top, 4, steel);
        s.rod(top, bar, 1.1, chrome);
        s.rod(bar - Y * 35, bar + Y * 35, 2, steel);
        s.rod({30, -26, 69}, {30, 26, 69}, 7, pad);
        s.beam({76, 0, 69}, {30, 0, 69}, 5);
        for (double k : Athlete::sides) {
            V end = bar + Y * (35 * k);
            s.rod(end, end + Y * (24 * k) - Z * 9, 2.1, blue);
            V hand = end + Y * (11 * k) - Z * 4;
            h.reach(k, hand, Y * (.58 * k) - X * .23 - Z, Y - Z * (.375 * k));
            h.plant(k, {49, 15 * k, 9}, X + Z);
        }
        h.draw();
    });
    add("facePull", 24, 10, .46, [](Scene& s, double t) {
        s.view(39, 10);
        double p = wave(t);
        Athlete h(s, {0, 0, 95}, up(-6));
        V center = h.shoulders + V{61 - 51 * p, 0, 7 + 14 * p};
        double width = 10 + 24 * p;
        V anchor = {121, 0, 179};
        V junction = center + (anchor - center).unit() * sqrt(40 * 40 - width * width);
        pulley(s, {121, 0, 0}, 34 * p, 182);
        s.rod(anchor, junction, 1.1, chrome);
        for (double k : Athlete::sides) {
            h.plant(k, {12 * k, k * 17, 9});
            V hand = center + Y * (k * width);
            s.rod(junction, hand, 1.6, blue);
            s.ball(hand + (hand - junction).unit() * 4, 3.8, blue);
            h.reach(k, hand, Y * k - X * .8 - Z * .6, hand - junction);
        }
        h.draw();
    });
}
