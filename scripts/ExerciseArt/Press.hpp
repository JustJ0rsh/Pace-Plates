void presses() {
    for (string key : {"shoulderPress", "dumbbellShoulderPress", "standingDumbbellPress", "arnoldPress",
                       "bandShoulderPress", "smithShoulderPress", "machineShoulderPress"}) {
        add(key, 24, 9, 0, [=](Scene& s, double t) {
            bool arnold = key == "arnoldPress", bands = key == "bandShoulderPress",
                 smith = key == "smithShoulderPress", machine = key == "machineShoulderPress";
            bool overhead = key == "shoulderPress";
            bool seated = !bands && !overhead && key != "standingDumbbellPress";
            s.view(overhead ? 42 : 65, 7);
            double p = wave(t), a = ease(p * 1.6);
            Athlete h(s, seated ? V{0, 0, 57} : V{0, 0, 96.6}, up(seated ? -6 : 0));
            if (seated) {
                bench(s, {-12, 0, 45}, {34, 0, 45});
                s.beam({-10, 0, 53}, {-17, 0, 122}, 31, pad, 7);
            } else
                h.stance();
            V mid = h.shoulders + V{smith ? 17. : 12 - 11 * p, 0, 6 + 56.45 * p};
            double width = mix(45., 26., p);
            if (overhead) {
                width = 31;
                // Clear the chin before bringing the bar into line with the shoulders.
                mid = h.shoulders + V{13 - 12 * ramp(.41, .81, p), 0, 5 + 56.75 * p};
                h.look = up(-14 * (1 - ramp(.48, .67, p)));
                barbell(s, mid, 72, 14);
            } else if (smith) {
                width = 43;
                mid.z = h.shoulders.z + 6 + 50 * p;
                barbell(s, mid);
            }
            for (double k : Athlete::sides) {
                if (seated) h.plant(k, {48, k * 19, 9}, X + Z, X.rotate(Z, 10 * k));
                V hand = mid + Y * (width * k), pole = -Z + Y * (.2 * k) + X * .12;
                V grip = Y;
                if (arnold) {
                    hand.x += (1 - a) * 14;
                    hand.y -= (1 - a) * 27 * k;
                    grip = Y.rotate(Z, 180 * (1 - a) * k);
                    pole = -Z + X * (.72 - .58 * a) + Y * (.28 * k);
                }
                if (smith) {
                    V base = {mid.x, 69 * k, 0};
                    s.rod(base, base + Z * 190, 2.1, steel);
                    s.beam(base - X * 35, base + X * 35, 6);
                    s.rod(hand + Y * (26 * k) - Z * 6, hand + Y * (26 * k) + Z * 6, 3, steel);
                } else if (machine) {
                    V pivot = {-30, k * 48, 140};
                    s.beam({-30, k * 48, 0}, pivot, 5);
                    s.beam({-49, k * 48, 3}, {27, k * 48, 3}, 6);
                    V tip = pivot + ahead(-38 + p * 76) * 48;
                    hand = tip - Y * (11 * k);
                    s.beam(pivot, tip, 5);
                    s.rod(tip, tip - Y * (19 * k), 2, blue);
                    s.rod(pivot, pivot + Y * (5 * k), 6, blue);
                } else if (bands) {
                    s.rod({3, k * 18, 1}, hand, .95, band);
                    s.rod(hand - Y * 7, hand + Y * 7, 1.9, trim);
                } else if (!overhead)
                    dumbbell(s, hand, grip);
                h.reach(k, hand, pole, grip);
            }
            h.draw();
        });
    }
}

// A press towards the ceiling with independent implements, a shortened floor/board
// range, or the elbows held high in the JM press.
void chest() {
    for (string key : {"benchPress", "inclinePress", "declinePress", "smithPress", "smithInclinePress",
                       "smithDeclinePress", "chestFly", "inclineFly", "declineFly", "skullCrusher",
                       "dumbbellPress", "inclineDumbbellPress", "declineDumbbellPress", "dumbbellFloorPress",
                       "floorPress", "boardPress", "jmPress", "closeGripPress", "speedBenchPress"}) {
        bool incline = key == "inclineDumbbellPress" || key == "inclinePress" || key == "smithInclinePress" ||
                       key == "inclineFly";
        bool decline = key == "declineDumbbellPress" || key == "declinePress" || key == "smithDeclinePress" ||
                       key == "declineFly";
        bool fly = key.ends_with("Fly"), smith = key.starts_with("smith"), skull = key == "skullCrusher";
        bool floor = key == "floorPress" || key == "dumbbellFloorPress", board = key == "boardPress";
        bool db = key == "inclineDumbbellPress" || key == "declineDumbbellPress" || key == "dumbbellPress" ||
                  key == "dumbbellFloorPress";
        bool jm = key == "jmPress", speed = key == "speedBenchPress", close = key == "closeGripPress" || jm;
        add(key, speed ? 18 : 24, speed ? 7 : 9, speed ? .19 : 0, [=](Scene& s, double t) {
            s.view(fly     ? -67
                   : jm    ? -29
                   : close ? 54
                   : skull ? 17
                   : db    ? 31
                           : -37,
                   fly     ? 24
                   : skull ? 11
                   : db    ? 21
                           : 13);
            double p = speed ? ramp(0, .27, t) - ramp(.38, .96, t) : wave(t);
            double angle = incline ? 30 : decline ? -16 : 0;
            V line = up(angle - 90);
            Athlete h(s, {0, 0, floor ? 12. : decline ? 68. : 55.}, line);
            h.look = up(angle - 86);
            if (!floor) {
                V base = h.hip - h.front * 12;
                bench(s, base + line * 81, base - line * 6);
                if (decline) {
                    s.rod({59, -23, 51}, {59, 23, 51}, 6, pad);
                    s.beam({59, 0, 51}, {59, 0, 3}, 6);
                } else if (incline) {
                    s.beam({-6, 0, 40}, {29, 0, 40}, 31, pad, 7);
                }
            }
            if (board)
                for (int j = 0; j < 3; j++)
                    s.box(h.shoulders + V{12, 0, 15 + j * 4.2}, {32, 16, 4}, wood);
            // The touch point is measured normal to the tilted chest. A guided bar stays on its rail.
            double startX = jm ? -6 : close ? 20 : incline ? 13 : decline ? 16 : db ? 15 : 12;
            double touch = (14.2 - startX * sn(angle)) / cs(angle);
            double bottom = floor ? 25 : board ? 27 : jm ? 21 : db ? (incline ? 18 : decline ? 24 : 21) : touch;
            double grip = jm ? 21 : close ? 24 : floor ? 44 : db ? 45 : incline ? 40 : 42;
            double lateral = db ? 2 : grip - 20;
            double top = sqrt(62.85 * 62.85 - lateral * lateral - (smith ? startX * startX : 0));
            V bar = h.shoulders + V{smith ? startX : startX * (1 - p), 0, mix(bottom, top, p)};
            if (!db && !fly && !skull) barbell(s, bar, 71, 16);
            for (double k : Athlete::sides) {
                if (decline)
                    h.plant(k, {51, 14 * k, 40}, X + Z, ahead(12), up(-12));
                else
                    h.plant(k, {floor ? 59. : 50., k * 23, 9}, X + Z, X.rotate(Z, 14 * k));
                if (fly) {
                    double a = 3 + 87 * p;
                    V normal = mix(h.front, Z, p).unit();
                    V u = normal * sn(a) + Y * (k * cs(a));
                    V v = normal * sn(a + 20) + Y * (k * cs(a + 20));
                    V gripAxis = normal.cross(Y);
                    V hand = h.poseArm(k, u, v, gripAxis);
                    dumbbell(s, hand, gripAxis);
                    continue;
                }
                if (skull) {
                    V hand = h.poseArm(k, ahead(93), ahead(199 - 106 * p));
                    if (k < 0) barbell(s, hand - Y * hand.y, 46, 9);
                    continue;
                }
                if (smith) {
                    V base = {bar.x, 63 * k, 0};
                    double height = incline ? 166 : 144;
                    s.rod(base, base + Z * height, 2.1, steel);
                    s.beam(base - X * 47, base + X * 63, 6);
                    s.beam(base + Z * height - X * 16, base + Z * height + X * 12, 6);
                    s.rod(base + Z * (bar.z - 6), base + Z * (bar.z + 6), 3.7, steel);
                }
                V hand = bar + Y * (k * (db ? mix(grip, 22., p) : grip));
                if (db) dumbbell(s, hand);
                if (speed) {
                    V base = {-54, 61 * k, 3};
                    s.beam(base - X * 28, base + X * 28, 5);
                    s.rod(base, bar + Y * (60 * k), 1.25, band);
                }
                V pole =
                    jm ? X + Y * (.96 * k) : X * (close ? 1.2 : decline || db ? .72 : .5) +
                                                  Y * (k * (close ? .45 : 1)) - Z * .18;
                h.reach(k, hand, pole);
            }
            h.draw();
        });
    }
    for (string key : {"machineChestPress", "machineInclinePress", "machineDeclinePress"}) {
        add(key, 24, 9, .05, [=](Scene& s, double t) {
            s.view(29, 9);
            Athlete h(s, {0, 0, 57}, up(-5));
            bench(s, {-12, 0, 45}, {30, 0, 45});
            s.beam({-10, 0, 54}, {-17, 0, 125}, 32, pad, 8);
            double a = key == "machineInclinePress"   ? 28
                       : key == "machineDeclinePress" ? -23
                                                      : 0,
                   p = wave(t);
            V start = h.shoulders + V{19, 0, -5}, end = h.shoulders + ahead(a) * 60.25;
            V pivot = (start + end) * .5 + (end - start).unit().cross(Y) * 75;
            V handle = pivot + (mix(start, end, p) - pivot).unit() * (start - pivot).length();
            for (double k : Athlete::sides) {
                V joint = pivot + Y * (51 * k), tip = handle + Y * (51 * k);
                V post = {-32, k * 51, joint.z};
                s.beam({-32, k * 51, 3}, post, 5);
                s.beam(post, joint, 5);
                s.beam({-32, k * 51, 3}, {68, k * 51, 3}, 6);
                s.beam(joint, tip, 4);
                s.rod(joint, joint + Y * (k * 5), 6, blue);
                s.rod(tip, tip - Y * (k * 23), 2, blue);
                h.reach(k, handle + Y * (37 * k), Y * k - Z * .85 - X * .2);
                h.plant(k, {46, 19 * k, 9}, X + Z);
            }
            h.draw();
        });
    }
    for (string key : {"cableFly", "bandChestPress", "bandPullApart", "pecDeck", "reversePecDeck"}) {
        add(key, 24, 9, key == "bandPullApart" ? .5 : .23, [=](Scene& s, double t) {
            bool fly = key == "cableFly", chest = key == "bandChestPress", apart = key == "bandPullApart";
            bool seated = key == "pecDeck" || key == "reversePecDeck";
            bool reverse = key == "reversePecDeck";
            s.view(fly ? 62 : apart ? 71 : reverse ? -54 : 48, fly || seated ? 24 : 11);
            double p = wave(t), open = reverse || apart ? p : 1 - p;
            Athlete h(s, seated ? V{0, 0, 57} : V{-4, 0, 93}, up(seated ? 0 : apart ? 0 : 8));
            if (seated) {
                bench(s, {-15, 0, 45}, {31, 0, 45});
                double pos = key == "pecDeck" ? -14 : 15;
                s.beam({pos, 0, 51}, {pos, 0, 112}, 28, pad, 6);
                double post = reverse ? 80 : -25;
                s.beam({post, 0, 0}, {post, 0, 154}, 7);
                s.beam({post, 0, 154}, {0, 0, 154}, 6);
            }
            for (double k : Athlete::sides) {
                if (seated)
                    h.plant(k, {47, 18 * k, 9}, X + Z);
                else
                    h.plant(k, {apart ? 0. : 18 * k, k * 15, 9}, X + Y * (k * .22));
                double a = (apart ? 1 : -12) + open * (apart ? 75 : 95);
                double reach = apart ? 62.3 : 61.2;
                V hand = h.arm(k).root + V{reach * cs(a), reach * k * sn(a), -6};
                if (chest) hand = h.shoulders + V{18 + 44.65 * p, k * (37 - 18 * p), -11 + 10 * p};
                h.reach(k, hand, -Z + Y * (k * (chest ? 1.0 : .5)), Z);
                if (fly) {
                    V base = {-45, k * 113, 0};
                    pulley(s, base, p * 22);
                    V start = base + Z * 143;
                    s.rod(start, hand, .96, chrome);
                    s.ball(start, 4, blue);
                } else if (chest) {
                    V start = {-72, k * 26, 137};
                    s.beam(start - Z * 137, start + Z * 12, 5);
                    s.rod(start, hand, 1.15, band);
                } else if (seated) {
                    V pivot = {0, 20 * k, 154};
                    s.beam({0, 0, 154}, pivot, 6, steel, 6, X);
                    s.beam(pivot, {hand.x, hand.y, 154}, 4);
                    s.rod({hand.x, hand.y, 154}, hand, 2, steel);
                }
                if (!apart) s.rod(hand - Z * 9, hand + Z * 9, 1.9, blue);
            }
            if (apart) s.rod(h.arm(-1).end, h.arm(1).end, 1.7, band);
            h.draw();
        });
    }
}
