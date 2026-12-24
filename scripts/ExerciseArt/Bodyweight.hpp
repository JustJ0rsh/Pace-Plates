// Bring the heel up around the front of the shoe without sliding the toe.
double heelShift(double pitch) { return 19 * (1 - cs(pitch)) + 9 * sn(pitch); }
double ankleHeight(double pitch) {
    return max(9 * cs(pitch) + 18.6 * sn(pitch), 8.3 * cs(pitch) + 19.8 * sn(pitch));
}

void lunges() {
    for (string key :
         {"lunge", "walkingLunge", "reverseLunge", "jumpLunge", "bodyweightLunge", "bodyweightSplitSquat",
          "bulgarianBodyweight", "splitStance", "splitSquat", "barbellBulgarian"}) {
        bool walk = key == "walkingLunge", rev = key == "reverseLunge", jump = key == "jumpLunge";
        bool bar = key == "barbellBulgarian",
             bulgarian = bar || key == "bulgarianBodyweight" || key == "splitSquat";
        bool split = bulgarian || key == "bodyweightSplitSquat" || key == "splitStance";
        bool loaded = walk || key == "splitStance" || key == "splitSquat" || key == "lunge";
        add(key,
            walk || jump ? 44 : 26,
            jump ? 5 : 9, 0, [=](Scene& s, double t) {
                s.view(24, 9);
                double f = walk || jump ? cycle(t * 2) : t, p = wave(f);
                double spread = split ? 1 : 1 - ramp(.14, .46, f) + ramp(.54, .86, f);
                double swap = jump ? 1 - 2 * ramp(.31, .69, f) : 1;
                double swapSide = (jump || walk) && t >= .5 ? -1 : 1;
                double flight = jump ? clamp((f - .28) / .44) : 0, air = 4 * flight * (1 - flight);
                constexpr double heelLift = 70;
                double heel = heelLift * spread;
                double pivot = heelShift(heel);
                double x = rev ? -40 * spread : split ? (bulgarian ? 4 + 14 * p : 10 * p)
                                    : walk || jump ? 0 : 40 * spread + pivot;
                if (jump) s.groundRadius = 73;
                double z = 54 + (bulgarian ? 39.5 : split ? 37 : jump ? 40 : 42) * p + 16 * air;
                Athlete h(s, {x, 0, z}, up(bulgarian ? 19 - 11 * p : 11 - 8 * p));
                if (key == "bulgarianBodyweight")
                    chair(s, -42, 42, 1);
                else if (bulgarian)
                    bench(s, {-82, 0, 42}, {-44, 0, 42});
                V rack = h.backRack();
                if (bar) barbell(s, rack);
                for (double k : Athlete::sides) {
                    double leg = -k * swapSide;
                    double travel = leg * 40 * spread;
                    double height = 0;
                    if (walk) {
                        double ahead = 1 - 2 * ramp(.12, .88, f);
                        travel = leg * 40 * ahead;
                        if (leg < 0) height = 16 * p;
                    }
                    if (jump) travel = leg * 40 * swap;
                    double rear = clamp(-travel / 40);
                    double roll = rear * heelLift + 19 * air * (1 - rear);
                    V foot = ahead(-roll), soleUp = up(roll);
                    // The rear shoe rotates around the ball of the foot as the heel lifts.
                    V ankle = {(split ? 0. : x) + travel, k * 13, ankleHeight(roll) + height + 13 * air};
                    V kneePath = X + Y * (.08 * k) - Z * (.55 * rear);
                    if (bulgarian && leg < 0) {
                        ankle = {-43, k * 13, 50.3};
                        foot = ahead(-145);
                        soleUp = up(145);
                        kneePath = -Z + X * .3;
                    }
                    if (rev && leg < 0) ankle.z += 10 * sn(180 * spread);
                    if (!rev && !walk && !jump && !split && leg > 0) ankle.z += 10 * sn(180 * spread);
                    h.plant(k, ankle, kneePath, foot, soleUp);
                    if (bar)
                        h.reach(k, rack + Y * (44 * k), -Z - X * .35);
                    else if (loaded) {
                        V hand = h.poseArm(k, -Z + Y * (k * .22), -Z, X);
                        dumbbell(s, hand, X);
                    } else if (jump) {
                        V u = ahead(-90 - 53 * leg * swap);
                        h.poseArm(k, u, ahead(15 - 42 * leg * swap), X);
                    } else
                        h.reach(k, h.shoulders + V{26, 5 * k, -4}, -Z - X * .1);
                }
                h.draw();
            });
    }
    for (bool db : {false, true})
        add(db ? "stepUp" : "stepUpBodyweight", 24, 10, .12, [=](Scene& s, double t) {
            s.view(25, 11);
            double p = wave(t);
            s.box({25, 0, 19}, {44, 63, 38}, pad);
            s.box({25, 0, 38}, {45, 64, 3}, trim);
            Athlete h(s, {21 - 44 * pow(1 - p, 3), 0, 91 + 44 * p}, up(22 - 21 * p));
            h.plant(-1, {21, -12, 48.5}, X);
            // The trailing heel rises before the foot swings over the edge of the box.
            double roll = 49 * (ramp(0, .27, p) - ramp(.5, 1, p));
            double clearance = 45 * ramp(.19, .62, p) - 5.5 * ramp(.70, 1, p);
            double x = 21 - (52 - heelShift(roll)) * (1 - ramp(.50, .91, p));
            V trailing = {x, 12, clearance + ankleHeight(roll)};
            h.plant(1, trailing, X, ahead(-roll), up(roll));
            for (double k : Athlete::sides) {
                if (db) {
                    V hand = h.poseArm(k, -Z + Y * (.3 * k), -Z, X);
                    dumbbell(s, hand, X);
                } else
                    h.reach(k, h.shoulders + V{27, 4 * k, -8}, -Z);
            }
            h.draw();
        });
    for (bool machine : {false, true})
        add(machine ? "calfRaise" : "standingCalf", 18, 11, .5, [=](Scene& s, double t) {
            s.view(32, 6);
            V foot = ahead(-36 * wave(t));
            V shift = X * 17 - Z * 9 - foot * 17 + up(36 * wave(t)) * 9 + Z * (machine ? 20.5 : 0.);
            Athlete h(s, shift + Z * 96.6);
            if (machine) {
                s.box({15, 0, 10}, {15, 52, 21}, trim);
                s.beam({-40, 0, 3}, {52, 0, 3}, 12);
            }
            for (double k : Athlete::sides) {
                h.plant(k, shift + V{0, 14 * k, 9}, X, foot, up(36 * wave(t)));
                if (machine) {
                    V support = {-28, k * 28, 0}, padCenter = h.shoulders + Y * (k * 19) + Z * 11;
                    s.beam(support, support + Z * 205, 6);
                    s.beam(support - X * 13 + Z * 3, support + X * 78 + Z * 3, 6);
                    s.box(padCenter, {31, 14, 9}, pad);
                    V arm = support + Z * (padCenter.z + 6);
                    s.beam(arm, arm + X * 55, 6);
                    s.rod(arm + X * 55, arm + X * 55 - Z * 43, 2, blue);
                    s.rod(arm - Z * 40, arm - Z * 40 + Y * k * 17, 2, steel);
                    s.rod(arm - Z * 40 + Y * (k * 5), arm - Z * 40 + Y * (k * 11), 13, blue, 28);
                    h.reach(k, arm + X * 55 - Z * 31, -Z, Z);
                } else
                    h.poseArm(k, -Z + Y * (k * .15), -Z + X * .2, X, true);
            }
            h.draw();
        });
}

void plankWork() {
    for (string key : {"pushUp", "kneePushUp", "mountainClimber", "shoulderTap", "renegadeRow", "widePushUp",
                       "inclinePushUp", "pikePushUp", "highPlank"}) {
        bool knee = key == "kneePushUp", standard = key == "pushUp";
        bool row = key == "renegadeRow", climb = key == "mountainClimber", tap = key == "shoulderTap";
        bool incline = key == "inclinePushUp", wide = key == "widePushUp", pike = key == "pikePushUp",
             hold = key == "highPlank";
        add(key,
            row || tap ? 36
            : hold     ? 8
            : climb    ? 32
                       : 24,
            climb  ? 4
            : hold ? 32
                   : 9,
            row || tap ? .75
            : climb    ? .25
                       : .41,
            [=](Scene& s, double t) {
                s.view(wide      ? 57
                       : tap     ? 67
                       : pike    ? 10
                       : incline ? -22
                                 : 21,
                       wide  ? 26
                       : tap ? 6
                       : row ? 20
                             : 11);
                double push = incline || wide || knee || standard ? wave(t) : 0;
                double shoulderHeight = incline ? 108 - 29 * push
                                        : wide  ? 61 - 39 * push
                                        : row   ? 70.5
                                        : knee  ? 65 - 44 * push
                                        : standard ? 64.3 - 44 * push
                                                   : 66.1;
                double tilt = asin((shoulderHeight - 19) / 142) * 360 / tau;
                V ankle = {-85, 0, 19}, spine = ahead(tilt), hip = ankle + spine * (climb ? 87.8 : 88);
                if (knee) {
                    tilt = asin((shoulderHeight - 6) / 98) * 360 / tau;
                    spine = ahead(tilt);
                    hip = V{-37, 0, 6} + spine * 44;
                }
                if (pike) {
                    // Lower the head forward of the hands, keeping the forearms upright at the bottom.
                    double angle = 63 - 22 * wave(t);
                    ankle.z = ankleHeight(75);
                    hip = ankle + ahead(angle) * 88;
                    spine = ahead(-40 - 12 * wave(t));
                }
                Athlete h(s, hip, spine);
                if (hold) h.look = ahead(tilt + wave(t));
                if (incline) chair(s, 12, 43, -1);
                for (double k : Athlete::sides) {
                    double active = wave(cycle(t + (k < 0 ? .5 : 0)) * 2) * ((k < 0) == (t >= .5) ? 1 : 0);
                    if (climb) {
                        V foot = {-85 + 89 * active, 14 * k, 19 + 7 * sn(180 * active)};
                        h.plant(k, foot, X - Z * .45, -Z, X);
                    } else if (knee)
                        h.poseLeg(k, -spine, ahead(143), ahead(197), ahead(287));
                    else if (pike)
                        h.poseLeg(k, -ahead(63 - 22 * wave(t)), -ahead(63 - 22 * wave(t)), -75);
                    else
                        h.poseLeg(k, -spine + Y * (k * (row || tap ? .18 : .04)),
                                  -spine + Y * (k * (row || tap ? .18 : .04)), -Z, X);
                    V hand = {incline ? 22.
                              : wide  ? 44.
                              : knee || standard ? 38.
                                                : 48.,
                              k * (wide ? 43. : knee || standard ? 28. : 24.),
                              incline ? 46.
                              : row   ? 8.
                                      : 3.5};
                    V pole = -X + Y * (k * (wide ? 1.7 : .6));
                    if (pike) {
                        hand = {-11, 26 * k, 3.5};
                        pole = -X + Y * (k * .45);
                    } else if (tap) {
                        // Fold below the chest as the hand crosses to the opposite shoulder.
                        hand = mix(hand, h.shoulders - Y * (14 * k) + h.front * 11, active);
                        pole = mix(pole, -X * .12 + Y * (.32 * k) - Z, ramp(0, .85, active));
                        h.arm(k).palm = mix(X, X * .75 - Y * (.5 * k) + Z * .55, active).unit();
                    } else if (row)
                        hand = hand + V{-29, 6 * k, 39} * active;
                    if (row) dumbbell(s, hand, X);
                    h.reach(k, hand, pole, row ? X : Y, !row);
                    if (incline) h.arm(k).palm = X;
                }
                h.draw();
            });
    }
    add("wallPushUp", 24, 10, .39, [](Scene& s, double t) {
        s.view(-18, 10);
        V ankle = {-106.7, 0, 9};
        V spine = up(17 + 13 * wave(t));
        Athlete h(s, ankle + spine * 88, spine);
        s.box({3, 0, 99}, {6, 75, 198}, steel);
        for (double k : Athlete::sides) {
            h.poseLeg(k, -spine, -spine, X);
            V palm = {-3, 26 * k, 141};
            h.reach(k, palm, -Z + Y * (k * .55), Y, true);
            h.arm(k).palm = Z;
        }
        h.draw();
    });
    for (bool seated : {true, false})
        add(seated ? "chairDip" : "benchDip", 24, 9, .4, [=](Scene& s, double t) {
            s.view(26, 12);
            double p = wave(t);
            if (seated)
                chair(s, -5, 48, 1);
            else
                bench(s, {-47, 0, 48}, {-8, 0, 48}, 69);
            Athlete h(s, {11, 0, 58 - 24 * p}, up(-7));
            for (double k : Athlete::sides) {
                h.plant(k, {seated ? 51. : 73., 14 * k, 9}, X + Z);
                h.reach(k, {-11, k * 24, 51}, -X + Y * (.3 * k), Y, true);
                h.arm(k).palm = X;
            }
            h.draw();
        });
}

void burpee() {
    add("burpee", 80, 4, .85, [](Scene& s, double t) {
        // Squat to the floor, feet back together, push-up, tuck and vertical jump.
        s.view(18, 9);
        double crouch = ramp(.00, .18, t) - ramp(.68, .81, t);
        double out = ramp(.18, .30, t) - ramp(.56, .68, t);
        double push = ramp(.31, .43, t) - ramp(.43, .56, t);
        s.groundRadius = 47 + 48 * out;
        s.groundCenter = 4 - 33 * out;
        double flight = clamp((t - .805) / .145), air = 4 * flight * (1 - flight);
        double land = ramp(.93, .956, t) - ramp(.956, 1, t);
        V hip = {-18 * crouch, 0, 96.4 - 48 * crouch + 26 * air - 10 * land};
        V shoulder = hip + up(6 + 67 * crouch) * 54;
        V anchor = {-95, 0, 19};
        double tilt = asin((46 - 44 * push) / 142) * 360 / tau;
        shoulder = mix(shoulder, anchor + ahead(tilt) * 142, out);
        hip = mix(hip, anchor + ahead(tilt) * 87.8, out) + Z * (8 * sn(180 * out));
        Athlete h(s, hip, shoulder - hip);
        double armsUp = ramp(.714, .89, t) - ramp(.894, 1.101, t) - ramp(-.106, .101, t) + 1;
        for (double k : Athlete::sides) {
            V foot = {-95 * out, 14 * k, 9 + out * 10 + 12 * sn(180 * out) + 26 * air};
            V pole = X + Y * (k * .14) - Z * ramp(.12, .53, out);
            double pitch = 90 * out + 30 * sn(180 * out) + 29 * air;
            h.plant(k, foot, pole, ahead(-pitch), up(pitch));
            V hand = h.arm(k).root + ahead(-82 + 163 * armsUp) * 61;
            hand = mix(hand, {33, 29 * k, 3.5}, crouch);
            V reach = hand - h.arm(k).root;
            hand = h.arm(k).root + reach.unit() * min(reach.length(), 62.8);
            h.reach(k, hand, -X + Y * k * .72, Y, true);
        }
        h.draw();
    });
}
