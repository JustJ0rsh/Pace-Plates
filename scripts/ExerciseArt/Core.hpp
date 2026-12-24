void floorCore() {
    for (string key : {"birdDog", "catCow"}) {
        bool bird = key == "birdDog";
        add(key, bird ? 48 : 28, bird ? 8 : 14, bird ? .25 : 0, [=](Scene& s, double t) {
            s.view(bird ? 21 : 8, bird ? 18 : 6);
            Athlete h(s, {0, 0, 50}, ahead(16));
            h.look = ahead(bird ? 5 : 23 - 64 * wave(t));
            if (!bird) h.curve = 5 - 14 * wave(t);
            for (double k : Athlete::sides) {
                double l = bird ? max(0., k * sin(t * tau)) : 0;
                double a = bird ? max(0., -k * sin(t * tau)) : 0;
                l = ease(l);
                a = ease(a);
                double thigh = -90 - 90 * l;
                h.poseLeg(k, ahead(thigh), ahead(176 + 4 * l), -136 + 16 * l);
                V hand = h.arm(k).root + ahead(-91 + 97 * a) * 62.75;
                h.reach(k, hand, -X - Z, Y, true);
            }
            h.draw();
        });
    }
    for (string key : {"crunch", "deadBug", "bicycleCrunch", "flutterKick", "legRaise", "lyingKneeRaise",
                       "vUp", "sitUp", "weightedSitUp", "russianTwist"}) {
        bool crunch = key == "crunch", bug = key == "deadBug", bike = key == "bicycleCrunch",
             flutter = key == "flutterKick", v = key == "vUp";
        bool sit = key == "sitUp" || key == "weightedSitUp", twist = key == "russianTwist",
             knee = key == "lyingKneeRaise";
        add(key, bug ? 48 : 24,
            bug       ? 8
            : flutter ? 5
                      : 10,
            bug             ? .25
            : bike || twist ? .25
            : flutter       ? 0
                            : .46,
            [=](Scene& s, double t) {
                s.view(twist ? 53 : bike ? 34 : bug ? 24 : 14, twist ? 19 : bike ? 19 : bug ? 20 : 12);
                double p = wave(t), alternate = sin(t * tau);
                double bend = v         ? 5 + 57 * p
                              : crunch  ? 21 * p
                              : sit     ? 71 * p
                              : twist   ? 48
                              : bike    ? 18 + 10 * alternate * alternate
                              : flutter ? 7
                                        : 0;
                V spine = up(bend - 90);
                V side = Y.rotate(spine, alternate * (bike ? 43 : twist ? 58 : 0));
                Athlete h(s, {0, 0, 13}, spine, side);
                h.look = up(bend - 90 +
                            (crunch              ? 6 + 22 * p
                             : bug               ? 7
                             : v || sit || twist ? 13
                                                 : 9));
                if (bike) h.look = spine * cs(20) + h.front * sn(20);
                if (bike || sit || v || flutter) h.curve = -min(4., bend * .17);
                if (crunch) h.curve = -6 * p;
                for (double k : Athlete::sides) {
                    double a = clamp(.5 + .5 * alternate * k);
                    if (bug) {
                        double extend = ease(max(0., alternate * k)),
                               lowerArm = ease(max(0., -alternate * k));
                        h.poseLeg(k, ahead(90 - 77 * extend), ahead(-5 * extend), up(40), -X);
                        V dir = up(-87 * lowerArm);
                        h.poseArm(k, dir, dir, X, true);
                    } else if (bike) {
                        h.poseLeg(k, ahead(12 + 110 * a), ahead(8 - 26 * a), 60 - 26 * a);
                        V ear = h.shoulders + spine * 4 + h.look * 14 + side * (k * 11);
                        h.reach(k, ear, h.front - spine * .5 + side * (1.5 * a * k), side, true);
                        h.arm(k).palm = h.look;
                    } else if (twist) {
                        h.poseLeg(k, ahead(48), ahead(-33), up(43), -X);
                        V hand = h.shoulders + h.front * 40 - spine * 16 + side * (k * 4);
                        h.reach(k, hand, side * k - spine);
                    } else if (sit || crunch) {
                        h.plant(k, {56, k * 16, 9}, Z + X);
                    } else if (v) {
                        double rise = 6 + p * 68;
                        h.poseLeg(k, ahead(rise), ahead(rise - 4), rise + 46);
                        V dir = up(-86 + 135 * p) - Y * (.05 * p * k);
                        h.poseArm(k, dir, dir, Y, true);
                    } else {
                        double rise = flutter ? 15 + 11 * alternate * k : knee ? 10 + p * 103 : 9 + p * 77;
                        double shin = knee ? 6 - 30 * p : rise - 4;
                        h.poseLeg(k, ahead(rise), ahead(shin), shin + (flutter ? 47 : 62));
                        h.reach(k, h.hip + V{4, k * 24, -9}, Y * k - Z * .4, Y, true);
                        h.arm(k).palm = X;
                    }
                }
                if (sit || crunch) h.folded();
                if (key == "weightedSitUp")
                    s.rod(h.shoulders + h.front * 12 - spine * 13, h.shoulders + h.front * 16 - spine * 13,
                          14, blue, 28);
                h.draw();
            });
    }
    for (string key :
         {"sidePlank", "plank", "weightedPlank", "superman", "staticSquat", "wallSit"}) {
        add(key, 8, 35, 0, [=](Scene& s, double t) {
            double p = wave(t);
            s.view(13, 10);
            if (key == "sidePlank") {
                V axis = ahead(16), side = -up(-16);
                Athlete h(s, {0, 0, 39}, axis, side, side);
                h.look = ahead(16 + .9 * p);
                h.poseLeg(1, -axis, -axis, -Y, axis);
                V top = ahead(200.5);
                h.poseLeg(-1, top, top, -Y, -top);
                h.poseArm(1, -Z, -Y, X, true);
                h.poseArm(-1, Z, up(-5), Y, true);
                h.draw();
            } else if (key == "superman") {
                Athlete h(s, {0, 0, 12}, ahead(11 + .8 * p));
                h.look = X;
                for (double k : Athlete::sides) {
                    h.poseLeg(k, ahead(170), ahead(168), -144);
                    h.poseArm(k, ahead(7), ahead(7), Y, true);
                }
                h.draw();
            } else if (key == "wallSit") {
                s.view(22, 9);
                s.box({-15, 0, 64}, {5, 72, 128}, steel);
                s.box({-15, 0, 3}, {6, 74, 6}, trim);
                Athlete h(s, {0, 0, 53}, Z, Y, Y, 54 + .65 * p);
                h.look = up(1 + p);
                for (double k : Athlete::sides) {
                    h.plant(k, {44, 15 * k, 9}, X + Y * (.14 * k));
                    h.reach(k, h.shoulders + V{24, k * 5, -1}, -Z);
                }
                h.draw();
            } else if (key == "staticSquat") {
                s.view(42);
                Athlete h(s, {-22, 0, 52 + .5 * p}, up(32));
                h.look = up(22);
                h.stance(18, 15);
                for (double k : Athlete::sides)
                    h.reach(k, h.shoulders + V{30, 4 * k, -3}, -Z);
                h.draw();
            } else {
                Athlete h(s, {0, 0, 29.3}, ahead(6.6));
                h.look = ahead(6 + p);
                h.curve = -.55 * p;
                for (double k : Athlete::sides) {
                    h.poseLeg(k, ahead(-173), ahead(-173), -Z, X);
                    h.poseArm(k, -Z, X, Y, true);
                }
                if (key == "weightedPlank") {
                    V pad = h.shoulders - h.axis * 23 - h.front * (12 + p * .5);
                    s.rod(pad, pad - h.front * 5, 17, blue, 28);
                }
                h.draw();
            }
        });
    }
}

void coreEquipment() {
    for (string key : {"hangingLegRaise", "hangingKneeRaise", "pullUp", "pullUpAssist", "chinUp"}) {
        bool assist = key == "pullUpAssist", wide = assist || key == "pullUp", pull = wide || key == "chinUp",
             knee = key == "hangingKneeRaise";
        add(key, 24, 10, .48, [=](Scene& s, double t) {
            s.view(wide ? 68 : pull ? 46 : 25, 7);
            double p = wave(t);
            V bar = {0, 0, 226};
            // Let the face clear the bar before bringing the chin up and across it.
            double hang = wide ? 58.45 : 62.75;
            double lift = pull ? (hang - 3) * p : 0;
            double back = pull ? ramp(.02, .65, p) : 0, top = pull ? ramp(.78, 1, p) : 0;
            V center = {-(wide ? 7.5 : 10.7) * back, 0, bar.z - 54 - hang + lift};
            Athlete h(s, center, up(-12 * back + 6 * top));
            h.look = up(-10 * back + 25 * top);
            s.rod(bar - Y * 60, bar + Y * 60, 2, steel);
            if (assist) {
                for (double k : Athlete::sides) {
                    s.beam({33, 55 * k, 0}, {33, 55 * k, bar.z}, 5);
                    s.beam({33, 55 * k, bar.z}, {0, 55 * k, bar.z}, 5);
                    s.beam({-56, 55 * k, 3}, {55, 55 * k, 3}, 6);
                }
                double pad = center.z - 53;
                s.box({0, 0, pad}, {36, 44, 8}, blue);
                s.beam({0, 0, pad - 3}, {35, 0, pad - 3}, 6);
                s.beam({35, 0, 0}, {35, 0, 165}, 7);
            }
            for (double k : Athlete::sides) {
                V handle = bar + Y * (k * (wide ? 43 : 21));
                h.reach(k, handle, (wide ? Y * (1.3 * k) : X) - Z, key == "chinUp" ? -Y : Y);
                if (pull)
                    h.poseLeg(k, -Z, assist ? -X : -Z, assist ? -125 : -32);
                else {
                    double shin = -90 + p * (knee ? 22 : 89);
                    h.poseLeg(k, ahead(-88 + p * (knee ? 120 : 92)), ahead(shin), shin + 56);
                }
            }
            h.draw();
        });
    }
    for (bool assist : {false, true})
        add(assist ? "assistedDip" : "dip", 24, 10, .37, [=](Scene& s, double t) {
            s.view(30, 10);
            double p = wave(t), height = 111 - 33 * p;
            Athlete h(s, {0, 0, height}, up(5 + 11 * p));
            for (double k : Athlete::sides) {
                V rail = {38, 32 * k, 103};
                s.beam({-56, 32 * k, 3}, {59, 32 * k, 3}, 6);
                s.beam({38, 32 * k, 3}, rail, 6);
                s.rod(rail, rail - X * 56, 2, steel);
                s.rod(rail - X * 20, rail - X * 52, 2.3, blue);
                h.reach(k, {2, 32 * k, 103}, -X + Y * (.3 * k), X);
                if (assist)
                    h.poseLeg(k, -Z, -X, -125);
                else
                    h.poseLeg(k, ahead(-96), ahead(-155), ahead(-57), X);
            }
            if (assist) {
                s.beam({38, 0, 1}, {38, 0, 84}, 7);
                s.beam({0, 0, height - 56}, {38, 0, height - 56}, 6);
                s.box({0, 0, height - 53}, {34, 42, 8}, blue);
            }
            h.draw();
        });
    add("abWheel", 26, 10, .42, [](Scene& s, double t) {
        s.view(23, 12);
        double p = wave(t);
        V knee = {0, 0, 6}, hip = knee + up(-10 + p * 89) * 44;
        Athlete h(s, hip, ahead(24 - 13 * p));
        h.look = ahead(14 - 9 * p);
        double x = h.shoulders.x + sqrt(62.8 * 62.8 - pow(10 - h.shoulders.z, 2) - 16);
        V wheel = {x, 0, 10};
        s.rod(wheel - Y * 23, wheel + Y * 23, 1.8, chrome);
        s.rod(wheel - Y * 5, wheel + Y * 5, 10, blue, 28);
        s.rod(wheel - Y * 6, wheel + Y * 6, 5, pad);
        for (double k : Athlete::sides) {
            h.poseLeg(k, (knee - hip).unit(), ahead(176), -136);
            h.reach(k, wheel + Y * (k * 16), -X + Y * (k * .55) + Z * .3);
        }
        h.draw();
    });
    add("woodchop", 26, 9, .10, [](Scene& s, double t) {
        s.view(80, 10);
        double p = wave(t), turn = 57 - 113 * p;
        V side = Y.rotate(Z, turn), face = X.rotate(Z, turn);
        Athlete h(s, {0, 0, 93 - 10 * p}, Z + face * (.09 + .26 * p), side, Y.rotate(Z, .38 * turn));
        h.stance(24, 18);
        double pitch = 31 - 81 * p;
        V hand = h.shoulders + (face * cs(pitch) + Z * sn(pitch)) * 58.7;
        V grip = Z * cs(pitch) - face * sn(pitch);
        V anchor = {4, 114, 200};
        pulley(s, {4, 114, 0}, p * 54, 200);
        s.rod(anchor, hand, 1, chrome);
        s.rod(hand - grip * 10, hand + grip * 10, 2, blue);
        for (double k : Athlete::sides)
            h.reach(k, hand + grip * (4 * k), side * k - Z * .7, grip);
        h.draw();
    });
    add("cableCrunch", 24, 10, .4, [](Scene& s, double t) {
        s.view(21);
        double p = wave(t);
        pulley(s, {91, 0, 0}, p * 33, 183);
        V hip = {-14, 0, 48};
        Athlete h(s, hip, up(26 + 62 * p), Y, Y, 53 - 9 * p);
        h.curve = -9 * p;
        h.look = up(40 + 85 * p);
        V rope = h.shoulders + h.look * 32;
        s.rod({91, 0, 183}, rope, 1, chrome);
        for (double k : Athlete::sides) {
            h.poseLeg(k, -up(-18), ahead(176), -136);
            V hand = h.shoulders + h.look * 16 + Y * (13 * k);
            h.reach(k, hand, h.front - h.axis * .65, hand - rope);
            s.rod(rope, hand, 1.75, blue);
        }
        h.draw();
    });
}
