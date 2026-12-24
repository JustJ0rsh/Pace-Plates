void kettlebell(Scene& s, V handle, V down, V axis = Y, double r = 10) {
    V u = down.unit(), v = ortho(u, axis);
    V center = handle + u * (1.55 * r);
    s.oval(center, u, r * .94, r, r, blue, v);
    s.rod(handle - v * r, handle + v * r, 1.8, steel);
    for (double k : Athlete::sides) {
        V a = handle + v * (r * k);
        s.ball(a, 1.8, steel);
        s.rod(a, a + u * r, 1.8, steel);
    }
}

// Let the wrist extend under the bar so the elbows can come forward while the bar rests on the delts.
void rackGrip(Athlete& h, double k, V hand, double rack = 1, double sweep = 0) {
    auto& arm = h.arm(k);
    V axis = (hand - arm.root).unit();
    V outside = ortho(axis, Y * k).rotate(axis, -k * sweep);
    V elbow = mix(outside, X + Y * (.1 * k) + Z * .025, ramp(.95, 1, rack));
    double extension = 76 * ramp(.53, .98, rack);
    double reach = sqrt(25 * 25 + 8 * 8 + 2 * 25 * 8 * cs(extension));
    arm.end = hand;
    arm.bend = joint(arm.root, hand, elbow, 31, reach);
    arm.wrist = joint(arm.bend, hand, -Z, 25, 8);
}

void squats() {
    for (string key :
         {"backSquat", "frontSquat", "bodyweightSquat", "smithSquat", "gobletSquat", "boxSquat", "chainSquat",
          "beltSquat", "bandSquat", "kettlebellGobletSquat", "thruster", "jumpSquat", "dumbbellSquat"}) {
        bool chain = key == "chainSquat", box = chain || key == "boxSquat", belt = key == "beltSquat";
        bool banded = key == "bandSquat", thrust = key == "thruster", jump = key == "jumpSquat",
             db = key == "dumbbellSquat";
        bool smith = key == "smithSquat", front = key == "frontSquat", body = key == "bodyweightSquat";
        bool back = key == "backSquat" || smith || box;
        add(key,
            jump     ? 52
            : thrust ? 45
                     : 24,
            jump ? 3 : thrust ? 6 : 9, jump ? .49 : 0., [=](Scene& s, double t) {
                s.view(belt ? 68 : box ? 37 : front ? 24 : body ? 26 : 30, 9);
                double stand = thrust ? ramp(0, .34, t) - ramp(.71, 1, t) : wave(t);
                if (jump) s.groundRadius = 48;
                double flight = jump ? clamp((t - .31) / .36) : 0;
                double air = 4 * flight * (1 - flight);
                if (jump) stand = ramp(0, .35, t) - ramp(.60, 1, t);
                if (box) stand = ramp(.05, .46, t) - ramp(.54, .95, t);
                double d = 1 - stand, footZ = 9 + 31 * air;
                double width = box ? 24 : 18;
                double z = footZ + sqrt(88 * 88 - pow(width - 9, 2)) - .12 - (box ? 39.5 : 47) * d;
                bool racked = front || thrust || key == "gobletSquat" || key == "kettlebellGobletSquat";
                double tilt = racked ? 1 + 18 * d : smith ? 4 + 16 * d : back ? 11 + (box ? 34 : 29) * d
                                                                             : 4 + (body ? 29 : 24) * d;
                double sitBack = box ? 32 : jump ? 18 : (db || banded) ? 20 : racked ? 22 : 27;
                double hinge = smith ? 57 * sn(tilt) - 9.7 * cs(tilt) + 6 : sitBack * d;
                Athlete h(s, {-hinge, 0, z}, up(tilt));
                h.look = up(max(2., tilt - 10));
                V bar = h.backRack();
                if (box) {
                    s.box({-38, 0, 21}, {36, 49, 42}, pad);
                    s.box({-38, 0, 41}, {37, 50, 5}, trim);
                }
                if (front) bar = h.frontRack();
                if (back || front) barbell(s, bar, 74, 19);
                if (belt) {
                    s.box({0, 0, -4}, {118, 87, 8}, steel);
                    s.beam({51, 0, 0}, {51, 0, 112}, 6);
                    s.rod({51, -32, 111}, {51, 32, 111}, 2.3, trim);
                    s.oval(h.hip + h.axis * 6, h.axis, 7, 19, 14, blue);
                    V ring = h.hip + X * 12 - Z * 6;
                    for (double k : Athlete::sides)
                        s.rod(h.hip + Y * (16 * k) + Z * 6, ring, 2, blue);
                    s.rod(ring, {2, 0, 0}, 1.9, chrome);
                }
                for (double k : Athlete::sides) {
                    h.plant(k, {0, width * k, footZ}, X + Y * (.3 * k),
                            ahead(-29 * air).rotate(Z, 14 * k));
                    if (back) {
                        h.reach(k, bar + Y * (44 * k), -Z - X * .35);
                        if (smith) {
                            V post = {-6., 61 * k, 0};
                            s.rod(post, post + Z * 184, 2, steel);
                            s.beam(post - X * 32, post + X * 52, 6);
                            s.rod(post + Z * (bar.z - 6), post + Z * (bar.z + 6), 3.7, steel);
                            s.beam(post + Z * 184 - X * 12, post + Z * 184 + X * 16, 5);
                        }
                        if (chain) {
                            V anchor = bar + Y * (62 * k);
                            for (int i = 0; i < 30; i++) {
                                V center = anchor - Z * (5.2 * i);
                                if (center.z < 2)
                                    center = {anchor.x + (.5 - (i % 2)) * 7 + 4 * sin(i * 2.),
                                              anchor.y + 6 * cos(i * 3.), 3.};
                                V linkSide = i % 2 ? Y : X;
                                for (double q : {-1., 1.}) {
                                    s.rod(center + linkSide * (q * 1.6) - Z * 2.7,
                                          center + linkSide * (q * 1.6) + Z * 2.7, .86, chrome, 6);
                                    s.rod(center + Z * (q * 2.7) - linkSide * 1.6,
                                          center + Z * (q * 2.7) + linkSide * 1.6, .86, chrome, 6);
                                }
                            }
                        }
                    } else if (front) {
                        rackGrip(h, k, bar + Y * (36 * k));
                    } else if (body) {
                        h.poseArm(k, ahead(-73 + 81 * d) + Y * k * .1, ahead(-57 + 70 * d), Y, true);
                    } else if (belt) {
                        h.reach(k, {51, 25 * k, 111}, -Z + Y * k);
                    } else if (thrust) {
                        double press = ramp(.31, .49, t) - ramp(.53, .71, t);
                        dumbbell(s, h.pressFromRack(k, press, false), X);
                    } else if (banded) {
                        V hand = h.shoulders + V{14, 37 * k, 3};
                        h.reach(k, hand, X * .8 - Z + Y * k * .24, X);
                        s.rod({6, (width + 7) * k, 0}, hand, 1.15, band);
                    } else if (jump) {
                        V arm = ahead(-125 + 208 * ramp(.03, .38, t) - 208 * ramp(.61, 1, t));
                        h.poseArm(k, arm + Y * k * .23, arm + Y * k * .2, X, true);
                    } else if (db) {
                        V hand = h.poseArm(k, -Z + Y * k * .44, -Z + Y * k * .16, X);
                        dumbbell(s, hand, X);
                    } else {
                        V handle = h.shoulders + X * 23 - Z * 5;
                        if (key == "gobletSquat") {
                            if (k < 0) dumbbell(s, handle - Z * 8, Z, 9.5);
                            h.reach(k, handle + Y * (8 * k), -Z + X * .2);
                        } else {
                            if (k < 0) kettlebell(s, handle, -Z);
                            h.reach(k, handle + Y * (10 * k) - Z * 4, -Z + X * .24);
                        }
                    }
                }
                h.draw();
            });
    }
}

void hinges() {
    for (string key : {"romanianDeadlift", "deadlift", "dumbbellRDL", "bandDeadlift", "speedDeadlift",
                       "powerClean", "kettlebellCleanPress", "dumbbellDeadlift"}) {
        bool clean = key == "powerClean", speed = key == "speedDeadlift", kb = key == "kettlebellCleanPress";
        bool rdl = key == "dumbbellRDL" || key == "romanianDeadlift", banded = key == "bandDeadlift";
        bool barLift = clean || speed || key == "deadlift" || key == "romanianDeadlift";
        add(key,
            clean ? 84
            : kb  ? 64
                  : 24,
            speed   ? 6
            : clean ? 4
            : kb    ? 5
                    : 8,
            clean   ? .45
            : kb    ? .41
            : speed ? .24
                    : 0,
            [=](Scene& s, double t) {
                s.view(kb ? 32 : clean ? 34 : 27, 9);
                double lift = clean   ? ramp(.04, .31, t) - ramp(.72, .98, t)
                              : kb    ? ramp(.04, .29, t) - ramp(.8, 1, t)
                              : speed ? ramp(.03, .34, t) - ramp(.51, .91, t)
                                      : wave(t);
                double catchDip = clean ? 15 * (ramp(.28, .39, t) - ramp(.42, .52, t)) : 0;
                double extend = clean ? 5 * (ramp(.22, .28, t) - ramp(.28, .35, t)) : 0;
                double depth = 1 - lift, hipX = -depth * (rdl ? 30 : kb ? 27 : 23);
                // The hips stay back until the bar passes the knees on a pull from the floor.
                bool fromFloor = !rdl && !kb;
                if (fromFloor) hipX = -(32 + 3 * sn(180 * depth)) * sn(90 * depth);
                bool dumbbellLift = !barLift && !banded && !kb;
                double drop = kb ? 20 : dumbbellLift ? 38.6 : clean ? 29.7 : 30.5;
                double hipZ = 96.5 - depth * drop - catchDip + extend;
                if (rdl) {
                    // Establish a soft knee early and keep that bend through the hip hinge.
                    double reach = 87.75 - 2.45 * ramp(0, .45, depth);
                    hipZ = 9 + sqrt(reach * reach - hipX * hipX - 36);
                }
                if (kb) hipZ -= 1.1;
                V hip = {hipX - catchDip * .46, 0, hipZ};
                double lean = fromFloor ? (dumbbellLift ? 76 : 71.8) * depth + 8 * sn(180 * depth)
                                        : (rdl ? 73 : 61) * depth;
                Athlete h(s, hip, up(lean + catchDip * .6));
                h.look = up(max(0., lean - 11 * depth));
                double rack = clean ? ramp(.25, .385, t) - ramp(.55, .78, t) : 0;
                double halfGrip = clean ? 36 : banded ? 30 : rdl ? 28 : 31;
                V bar = {13 + depth * (rdl ? -2. : 1.6), 0, 0};
                if (fromFloor) bar.x += (clean ? 1.85 : 1.4) * sn(180 * depth);
                double armReach = clean ? 63.85 : 62.8;
                bar.z = h.shoulders.z - sqrt(armReach * armReach - pow(bar.x - h.shoulders.x, 2) -
                                             pow(halfGrip - 20, 2));
                bar = mix(bar, h.frontRack(), rack);
                bar.x += 8 * sn(180 * rack);
                if (barLift) barbell(s, bar, 73, clean ? 22. : 21.);
                for (double k : Athlete::sides) {
                    h.plant(k, {0, (kb ? 22 : 15) * k, 9 + extend},
                            X + Y * (k * (kb ? .45 : fromFloor ? .17 : .22)),
                            ahead(-extend * 3).rotate(Z, (kb ? 16 : 7) * k));
                    if (barLift) {
                        V hand = bar + Y * (halfGrip * k);
                        if (clean) {
                            // Pull high and wide, then turn the elbows under the bar into the catch.
                            double open = ramp(.25, .297, t) - ramp(.705, .78, t);
                            double turn = ramp(.296, .385, t) - ramp(.55, .706, t);
                            rackGrip(h, k, hand, rack, 80 - 71 * open + 155 * turn);
                        } else
                            h.reach(k, hand, -X);
                        if (speed) {
                            V anchor = {11, 58 * k, 1};
                            s.beam(anchor - X * 30, anchor + X * 30, 3);
                            s.rod(anchor, bar + Y * (58 * k), 1.35, band);
                        }
                    } else if (kb) {
                        double press = ramp(.36, .51, t) - ramp(.60, .74, t);
                        if (k < 0) {
                            // Swing between the knees, then bring the elbow back to the ribs for the catch.
                            double turn = ramp(.164, .33, t) - ramp(.75, .895, t);
                            V hand = h.pressFromRack(k, press, true);
                            auto& arm = h.arm(k);
                            if (turn < 1) {
                                V swing = {-8 + 42 * ramp(0, .63, lift), -2 - 13 * ramp(.28, .65, lift), 0};
                                V delta = swing - arm.root;
                                swing.z = arm.root.z -
                                          sqrt(62.65 * 62.65 - delta.x * delta.x - delta.y * delta.y);
                                V pole = mix(-X - Y * .22 - Z * .3, (arm.bend - arm.root).unit(),
                                             ramp(.27, .96, turn));
                                hand = h.reach(k, mix(swing, hand, turn), pole);
                            }
                            // The weight rolls outside the forearm instead of travelling through it.
                            V bell = V{-.38 * turn, -1.2 * turn, -1 + .55 * turn}.unit();
                            V forearm = (arm.bend - hand).unit();
                            if (bell.dot(forearm) > cs(63))
                                bell = ortho(forearm, bell) * sn(63) + forearm * cs(63);
                            arm.grip = ortho(bell, mix(Y, X, turn));
                            kettlebell(s, hand, bell, arm.grip, 9.5);
                        } else
                            h.poseArm(k, -Z + Y * .4 - X * depth, -Z + Y * .26 - X * depth, X, true);
                    } else {
                        if (banded) {
                            V hand{bar.x, halfGrip * k, bar.z};
                            h.reach(k, hand, -X, Y);
                            s.rod({6, 21 * k, 1}, hand, 1.2, band);
                        } else {
                            // A neutral grip leaves a lane either side of the knees for the two bells.
                            double width = rdl ? 32 : 35;
                            V hand{rdl ? 11. : 5 + 4 * depth, k * width, 0};
                            hand.z = h.shoulders.z - sqrt(62.9 * 62.9 - pow(hand.x - h.shoulders.x, 2) -
                                                          pow(width - 20, 2));
                            h.reach(k, hand, -X, X);
                            dumbbell(s, hand, X, rdl ? 8. : 10.85);
                        }
                    }
                }
                h.draw();
            });
    }
}

void hamstrings() {
    for (bool extend : {false, true})
        add(extend ? "legExtension" : "seatedLegCurl", 24, 10, extend ? .45 : .35, [=](Scene& s, double t) {
            s.view(30, 10);
            Athlete h(s, {0, 0, 65}, up(-11));
            bench(s, {-19, 0, 53}, {35, 0, 53}, 47);
            s.beam({-13, 0, 60}, {-24, 0, 129}, 41, pad, 8);
            if (!extend) {
                s.rod({28, -24, 78}, {28, 24, 78}, 6, pad);
                s.beam({28, 24, 78}, {28, 24, 48}, 4);
            }
            V roller;
            for (double k : Athlete::sides) {
                double a = extend ? -94 + 90 * wave(t) : -6 - 94 * wave(t);
                h.poseLeg(k, X, ahead(a), ahead(a + 90), -ahead(a));
                h.reach(k, {6, 28 * k, 65}, -X + Y * (k * .5));
                s.rod({-8, 28 * k, 65}, {16, 28 * k, 65}, 2, steel);
                V direction = (h.leg(k).end - h.leg(k).bend).unit();
                roller =
                    h.leg(k).bend + direction * 36 + direction.cross(Y) * (extend ? 10 : -10) - Y * (9 * k);
            }
            s.rod(roller - Y * 25, roller + Y * 25, 7, blue);
            V pivot = {44, 25, 65};
            s.beam(pivot, roller + Y * 25, 5);
            s.beam({22, 23, 49}, pivot, 6);
            s.ball(pivot, 5, steel);
            h.draw();
        });
    for (string key : {"nordicCurl", "gluteHamRaise"}) {
        bool nordic = key == "nordicCurl";
        add(key, 30, 11, .44, [=](Scene& s, double t) {
            double p = nordic ? ramp(0, .62, t) - ramp(.66, 1, t) : wave(t);
            s.view(17, 10);
            V knee = {0, 0, nordic ? 10. : 88.}, axis = up(p * (nordic ? 68 : 88));
            Athlete h(s, knee + axis * 44, axis);
            V anchor = knee - X * 43;
            s.rod(anchor - Y * 25 + Z * 9, anchor + Y * 25 + Z * 9, 6, pad);
            if (nordic) {
                s.box({-15, 0, 2}, {58, 50, 4}, pad);
                for (double k : Athlete::sides)
                    s.beam({-43, 25 * k, 2}, {-43, 25 * k, 21}, 4);
            } else {
                s.rod(knee - Y * 26 - Z * 14 + X * 8, knee + Y * 26 - Z * 14 + X * 8, 15, pad, 24);
                s.rod(anchor - Y * 25 - Z * 10, anchor + Y * 25 - Z * 10, 6, blue);
                s.box(anchor - X * 9, {5, 53, 45}, steel);
                s.beam({-52, 0, 87}, {-52, 0, 2}, 6);
                s.beam({5, 0, 62}, {5, 0, 2}, 6);
                s.beam({-68, 0, 3}, {53, 0, 3}, 7);
                s.beam({-53, 0, 49}, {3, 0, 49}, 7);
            }
            for (double k : Athlete::sides) {
                h.poseLeg(k, -axis, -X, nordic ? -141 : -90);
                if (nordic) {
                    V guard = h.shoulders + h.front * (18 + 29 * p) - axis * (16 - 20 * p) + Y * (22 * k);
                    h.reach(k, guard, -axis, Y, true);
                }
            }
            if (!nordic) h.folded();
            h.draw();
        });
    }
    add("reverseHyper", 28, 9, .42, [](Scene& s, double t) {
        s.view(14, 11);
        bench(s, {-3, 0, 101}, {62, 0, 101}, 48);
        Athlete h(s, {0, 0, 113}, X);
        double swing = -77 - 99 * wave(t);
        V dir = ahead(swing);
        for (double k : Athlete::sides) {
            h.poseLeg(k, dir, dir, swing + 46);
            V end = {84, 27 * k, 88};
            s.rod({53, 21 * k, 96}, end, 2, steel);
            s.rod(end - Z * 11, end + Z * 10, 2, blue);
            h.reach(k, end, -Z + Y * k, Z);
        }
        V pivot = {0, 0, 98}, end = pivot + dir * 78;
        s.beam(pivot, end, 4);
        s.rod(end - Y * 33, end + Y * 33, 3, steel);
        for (double k : Athlete::sides) {
            s.rod(end + Y * (k * 24), end + Y * (k * 29), 13, blue, 24);
            s.rod(end + Y * (k * 11), h.leg(k).end, 2.4, pad);
        }
        h.draw();
    });
}

void legMachines() {
    add("legCurl", 24, 9, .42, [](Scene& s, double t) {
        s.view(24, 12);
        double a = 190 - 115 * wave(t);
        Athlete h(s, {0, 0, 77}, ahead(-8));
        bench(s, {-44, 0, 59}, {0, 0, 65}, 45);
        bench(s, {0, 0, 65}, {59, 0, 57}, 38);
        for (double k : Athlete::sides) {
            h.poseLeg(k, ahead(189), ahead(a), ahead(a + 90), -ahead(a));
            V handle = {67, k * 24, 46};
            s.rod({40, k * 17, 54}, handle, 2, trim);
            s.rod(handle - Z * 9, handle + Z * 9, 2, steel);
            h.reach(k, handle, Y * k + X * .5 - Z, Z);
        }
        V knee = h.leg(-1).bend + Y * 9, roller = knee + ahead(a) * 36 + ahead(a - 90) * 10;
        s.rod(roller - Y * 25, roller + Y * 25, 7, blue);
        s.beam(knee + Y * 25, roller + Y * 25, 5);
        s.beam({-21, 20, 56}, knee + Y * 25, 5);
        s.ball(knee + Y * 25, 5, steel);
        h.draw();
    });
    for (bool out : {false, true})
        add(out ? "hipAbduction" : "hipAdduction", 26, 9, 0, [=](Scene& s, double t) {
            s.view(82, 17);
            double spread = out ? 2 + 46 * wave(t) : 49 - 36 * wave(t);
            Athlete h(s, {0, 0, 67}, up(-9));
            bench(s, {-15, 0, 55}, {32, 0, 55}, 44);
            s.beam({-13, 0, 58}, {-24, 0, 131}, 32, pad, 8);
            for (double k : Athlete::sides) {
                V dir = X.rotate(Z, k * spread), side = Y.rotate(Z, k * spread);
                h.poseLeg(k, dir, -Z, dir);
                V pivot = {0, 9 * k, 44};
                V support = pivot + dir * 40 + side * (k * (out ? 11 : -11));
                s.beam(pivot, support, 6);
                s.beam(support, support + Z * 31, 5);
                V thighPad = support + Z * 23;
                s.beam(thighPad - dir * 10, thighPad + dir * 8, 8, blue, 22, side);
                V rest = h.leg(k).end - Z * 11;
                s.beam(support, rest, 4);
                s.box(rest + dir * 7, {29, 16, 4}, trim, dir, side);
                V handles = {-4, k * 29, 68};
                s.beam(handles - Z * 24, handles - Z * 4, 4);
                s.rod(handles - X * 11, handles + X * 11, 2, steel);
                h.reach(k, handles, -X + Y * k * .5, X);
            }
            h.draw();
        });
    add("legPress", 26, 10, .04, [](Scene& s, double t) {
        s.view(-21, 12);
        V hip = {0, 0, 34}, rail = ahead(43), toe = ahead(119), plate = toe.cross(Y);
        double travel = 54 + 33 * wave(t);
        V carriage = hip + rail * travel - plate * 12;
        Athlete h(s, hip, up(-42));
        bench(s, {-8, 0, 22}, {21, 0, 22}, 46);
        s.beam(hip - X * 10 - Z * 8, h.shoulders - X * 16, 39, pad, 8);
        s.beam(carriage - toe * 19, carriage + toe * 33, 78, pad, 6);
        for (double k : Athlete::sides) {
            V bearing = hip + rail * (travel + 26) + Y * (41 * k);
            s.beam(carriage + Y * (36 * k), bearing, 5);
            V base = {-9, k * 41, 25.6};
            s.beam(base, base + rail * 131, 5);
            s.beam(base - Z * 22, {97, k * 41, 3}, 6);
            s.beam({83, k * 41, 3}, base + rail * 125, 6);
            s.rod(bearing - rail * 8, bearing + rail * 8, 4, steel);
            s.rod(bearing, bearing + Y * (k * 23), 2, steel);
            s.rod(bearing + Y * (k * 6), bearing + Y * (k * 13), 18, blue, 32);
            h.plant(k, hip + rail * travel + Y * (k * 17), toe + Y * (.3 * k), toe, plate);
            V handle = {-6, 29 * k, 37};
            s.beam(handle - Z * 17, handle, 4);
            s.rod(handle - X * 12, handle + X * 12, 2, chrome);
            h.reach(k, handle, -X + Y * (k * .55), X);
        }
        h.draw();
    });
    add("hackSquat", 26, 10, .04, [](Scene& s, double t) {
        s.view(24, 11);
        V ankle = {40, 0, 27}, rail = up(-36), toe = ahead(36);
        V footplate = ahead(22), normal = footplate.cross(Y);
        V hip = ankle + rail * (52 + 35 * wave(t));
        Athlete h(s, hip, rail);
        s.beam(ankle - normal * 13 - footplate * 19, ankle - normal * 13 + footplate * 37, 76, pad, 8);
        s.beam(hip - toe * 16 - rail * 9, h.shoulders - toe * 16 + rail * 19, 41, pad, 8);
        for (double k : Athlete::sides) {
            h.plant(k, ankle + Y * (k * 17), toe + Y * (k * .3), footplate, normal);
            V foot = ankle - toe * 22 + Y * (k * 39);
            s.beam(foot, foot + rail * 165, 6);
            s.beam(foot + rail * 159, {-73, 39 * k, 4}, 6);
            s.beam({-87, k * 39, 4}, {75, k * 39, 4}, 7);
            V grip = h.arm(k).root + toe * 14 + rail * 9;
            s.beam(grip - toe * 35, grip, 15, pad, 9);
            s.rod(grip - rail * 12, grip + rail * 13, 1.9, steel);
            h.reach(k, grip, toe - rail * 2, rail);
            V hub = h.shoulders - toe * 22;
            s.rod(hub, hub + Y * (k * 58), 2.6, steel);
            s.rod(hub + Y * (46 * k), hub + Y * (52 * k), 19, blue, 32);
        }
        h.draw();
    });
}

void hipWork() {
    for (string key : {"hipThrust", "gluteBridge", "bridgeHold"}) {
        bool load = key == "hipThrust", hold = key == "bridgeHold";
        add(key, hold ? 8 : 24, hold ? 35 : 10, hold ? 0 : .45, [=](Scene& s, double t) {
            s.view(load ? 31 : 21, 10);
            double p = hold ? .98 + .02 * wave(t) : wave(t);
            V shoulder = {-50, 0, load ? 56. : 13.}, spine = up(-90 + (load ? 37 * (1 - p) : -23.7 * p));
            Athlete h(s, shoulder - spine * 54, spine);
            h.look = up(load ? -40 - 27 * p : -86);
            V bar = h.hip + h.front * 14;
            if (load) {
                bench(s, {-70, 0, 44}, {-42, 0, 44}, 65);
                barbell(s, bar, 74, 19);
                s.rod(bar - Y * 22, bar + Y * 22, 5, pad);
            }
            for (double k : Athlete::sides) {
                h.plant(k, {load ? 47. : 39., k * 16, 9}, Z + X * .4 + Y * (k * .22));
                if (load)
                    h.reach(k, bar + Y * (34 * k), -Z + Y * k);
                else
                    h.reach(k, {7, k * 24, 3.8}, Y * k - Z * .1, Y, true);
            }
            h.draw();
        });
    }
    add("goodMorning", 26, 10, .42, [](Scene& s, double t) {
        s.view(37, 13);
        double p = wave(t);
        Athlete h(s, {-31 * p, 0, 96.5 - 8.5 * p}, up(9 + 47 * p));
        h.look = up(7 + 41 * p);
        V bar = h.backRack();
        barbell(s, bar, 70, 15);
        for (double k : Athlete::sides) {
            h.plant(k, {0, 16 * k, 9}, X);
            h.reach(k, bar + Y * (k * 43), -h.axis - h.front * .68);
        }
        h.draw();
    });
    add("backExtension", 26, 10, .45, [](Scene& s, double t) {
        s.view(24, 7);
        V ankle = {-65, 0, 20}, axis = ahead(45), front = axis.cross(Y);
        V hip = ankle + axis * 88;
        Athlete h(s, hip, ahead(-41 + 86 * wave(t)));
        V padTop = hip - axis * 12 - front * 13;
        s.beam(padTop - axis * 34, padTop, 43, pad, 9);
        s.beam({-72, 0, 3}, {30, 0, 3}, 7);
        s.beam({10, 0, 3}, padTop - axis * 16, 6);
        V roller = ankle + axis * 8 + front * 9;
        s.rod(roller - Y * 25, roller + Y * 25, 8, blue);
        s.beam(ankle - axis * 8 - front * 15, ankle - axis * 8 + front * 18, 41, pad, 6);
        s.beam(ankle - axis * 10, roller, 4);
        for (double k : Athlete::sides)
            h.poseLeg(k, -axis, -axis, -front, axis);
        h.folded();
        h.draw();
    });
    add("kettlebellSwing", 34, 5, .46, [](Scene& s, double t) {
        s.view(26, 11);
        double swing = wave(t), stand = ramp(0, .38, t) - ramp(.68, 1, t);
        double hinge = 1 - stand;
        Athlete h(s, {-31 * hinge, 0, 95.9 - 20.4 * hinge}, up(64 * hinge));
        h.look = up(51 * hinge);
        V dir = ahead(-125 + 128 * swing);
        V handle = h.shoulders + dir * 60.8;
        kettlebell(s, handle, ahead(-139 + 137 * swing), Y, 10.6);
        for (double k : Athlete::sides) {
            h.plant(k, {0, k * 22, 9}, X + Y * (k * .5), X.rotate(Z, k * 15));
            h.reach(k, handle + Y * (7 * k), Y * k + Z * .1);
        }
        h.draw();
    });
}
