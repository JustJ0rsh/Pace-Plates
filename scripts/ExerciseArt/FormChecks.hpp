#pragma once
#include "Athlete.hpp"

// Regression checks for this rig's contact points and landmarks, in centimeters.
// Run on the camera pass, including the last-to-first transition.
struct FormChecks {
    const string& key;
    std::array<V, 2> previousSoles{};

    void inspect(const Athlete& h, int frame, double phase) {
        auto check = [&](bool ok, const char* message) {
            if (!ok) throw std::runtime_error(key + " frame " + std::to_string(frame) + " " + message);
        };
        const bool atPeak = abs(phase - .5) < .04;
        for (int i = 0; i < 2; ++i) {
            const auto& arm = h.arms[i];
            const auto& leg = h.legs[i];
            const double side = Athlete::sides[i];
            V toe = leg.foot.unit(), normal = ortho(toe, leg.soleUp);
            V shin = (leg.end - leg.bend).unit();
            check(normal.dot(previousSoles[i]) >= 0, "sole flipped");
            check(shin.dot(normal) < -.35 && shin.dot(toe) > cs(135), "foot folded against shin");
            previousSoles[i] = normal;

            if (key == "frontSquat" || (key == "powerClean" && phase >= .385 && phase <= .54)) {
                V bar = arm.end.reject(Y);
                V chin = h.shoulders + h.axis * 4 + h.look * 4.5 + h.side.cross(h.look) * 8;
                check((bar - chin).length() > 2.5 && (bar - h.shoulders).length() < 13, "front rack clearance");
                check(arm.bend.y * side > 10 && arm.bend.x > arm.root.x + 23 &&
                          abs(arm.bend.z - arm.root.z) < 6,
                      "elbows must stay forward and separate in the rack");
            }
            if (key == "backSquat") check(abs(arm.end.x - leg.end.x - 5) < 10, "bar outside stance");
            if (key == "smithSquat") check(abs(arm.end.x + 6) < .5, "bar left the guides");
            if (key == "dumbbellDeadlift" || key == "dumbbellRDL")
                check((arm.end.y - leg.bend.y) * side > 12, "dumbbell inside knee line");
            if (side > 0 && (key == "barbellBulgarian" || key == "bulgarianBodyweight" || key == "splitSquat")) {
                V instep = leg.end + toe * 18.8 - normal * 3;
                check(abs(instep.z - 42) < 1 && abs(leg.bend.y - leg.end.y) < 6, "rear leg off support");
            }
            if (key == "stepUp" || key == "stepUpBodyweight" || key == "stairs") {
                for (double distance : {-6.6, 0., 9., 16., 19.}) {
                    V sole = leg.end + toe * distance - normal * 9;
                    if (key == "stairs") {
                        double offset = cycle(phase * 2);
                        double step = floor((sole.x - .5) / 29 + offset) - offset;
                        check(sole.z >= 51 + 19 * step - .5, "shoe crossed a stair tread");
                    } else if (side < 0)
                        check(sole.x >= 2.5 && abs(sole.z - 39.5) < .5, "lead foot left the box");
                    else if (sole.x >= 2.5)
                        check(sole.z >= 39, "trailing shoe clipped the box");
                }
            }
            if (atPeak && (key == "gluteBridge" || key == "hipThrust" || key == "bridgeHold")) {
                V thigh = (leg.root - leg.bend).reject(Y).unit();
                check(thigh.dot(h.axis) > cs(10), "hips out of line with shoulders and knees");
            }
            if (key == "pikePushUp" && atPeak)
                check((arm.bend - arm.end).unit().z > cs(22), "forearm collapsed at bottom");
            if (key == "shoulderTap") {
                check((arm.bend - h.hip).reject(h.axis).length() > 16, "elbow inside chest");
                if (abs(phase - (side < 0 ? .75 : .25)) < .02)
                    check((arm.end - h.arms[1 - i].root).length() < 16, "missed opposite shoulder");
            }
            if (atPeak && (key == "pullUp" || key == "chinUp" || key == "pullUpAssist"))
                check(arm.end.z - h.shoulders.z < 6, "chin did not clear the bar");
            if (key == "freestyleSwim" && arm.bend.z > arm.root.z + 8)
                check(arm.end.z < arm.bend.z, "wrist led the recovery");
        }
    }
};
