#include "Athlete.hpp"
#include <iostream>

struct Motion {
    int frames, centiseconds;
    double poster;
    std::function<void(Scene&, double)> pose;
};

std::map<string, Motion> library;
void add(string name, int frames, int centiseconds, double poster, std::function<void(Scene&, double)> pose) {
    if (!library.emplace(name, Motion{frames, centiseconds, poster, pose}).second)
        throw std::runtime_error("Duplicate movement " + name);
}

#include "Press.hpp"
#include "Core.hpp"
#include "Pull.hpp"
#include "Legs.hpp"
#include "Bodyweight.hpp"
#include "Cardio.hpp"
#include "FormChecks.hpp"

void render(const std::filesystem::path& output, const string& key, const Motion& motion) {
    FormChecks checks{key};
    auto pose = [&](int i, bool check = false) {
        Scene scene;
        double phase = cycle(motion.poster + double(i) / motion.frames);
        if (check) scene.inspect = [&, i, phase](const Athlete& h) { checks.inspect(h, i, phase); };
        motion.pose(scene, phase);
        return scene;
    };
    // Fit one camera to the entire repetition, including the transition across the loop.
    Camera cam(pose(0));
    double worst = 0, step = 0;
    auto previous = pose(motion.frames - 1, true).joints;
    for (int i = 0; i < motion.frames; i++) {
        Scene current = pose(i, true);
        cam.fit(current);
        if (current.joints.size() < 12 || current.joints.size() != previous.size())
            throw std::runtime_error(key + " has an incomplete pose");
        for (size_t j = 0; j < current.joints.size(); j++) {
            auto [position, expected] = current.joints[j];
            double delta = (position - previous[j].position).length();
            double error =
                expected > 0 ? abs((position - current.joints[j - 1].position).length() - expected) : 0;
            if (!std::isfinite(delta + error) || error > .5 || delta > Athlete::thigh)
                throw std::runtime_error(key + " frame " + std::to_string(i) + " joint " + std::to_string(j) +
                                         " length error " + std::to_string(error) + " step " +
                                         std::to_string(delta));
            step = max(step, delta);
            worst = max(worst, error);
        }
        previous = current.joints;
    }
    vector<vector<uint8_t>> frames;
    for (int i = 0; i < motion.frames; i++)
        frames.push_back(Raster(cam).render(pose(i)));
    writeAnimation((output / (key + ".webp")).string(), motion.centiseconds, frames);
    std::cout << key << ' ' << motion.frames << " frames, " << int(cam.span()) << " cm, reach error "
              << round(100 * worst) * .01 << ", step " << round(100 * step) * .01 << "\n";
}

int main(int argc, char** argv) {
    try {
        presses();
        chest();
        floorCore();
        coreEquipment();
        rows();
        curls();
        ropeWork();
        armWork();
        backWork();
        squats();
        hinges();
        hamstrings();
        hipWork();
        legMachines();
        lunges();
        plankWork();
        burpee();
        gait();
        cardio();
        machines();
        cardioExtras();
        if (argc == 1) {
            for (auto& [key, clip] : library)
                std::cout << key << '\n';
            return 0;
        }
        if (argc < 3) throw std::runtime_error("Expected an output directory and one or more movement keys");
        for (int k = 2; k < argc; k++) {
            string key = argv[k];
            if (!library.contains(key)) throw std::runtime_error("Unknown movement " + key);
            render(argv[1], key, library.at(key));
        }
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
