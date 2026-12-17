# Exercise previews

The app ships the rendered loops in `WorkingOut/Resources/ExerciseAnimations`. Rebuilding the app uses those files directly. The renderer runs separately on macOS and requires Xcode command line tools, a C++20 compiler and libwebp. The original renders used Apple Silicon and Homebrew webp 1.6.0. Set `WEBP_PREFIX` to an existing installation with `include/webp` and `lib` to skip the Homebrew lookup.

## Review a change

From the repository root, render to a fresh directory first. Omit the names to render the full library. `JOBS` controls parallelism for a full render and defaults to four.

```sh
out=$(mktemp -d)
scripts/ExerciseArt/render.sh "$out" burpee deadBug birdDog
open "$out"
```

Check the first frame at thumbnail size, one full cycle at normal speed and the transition back to the start. Check both stances for alternating movements. Pay particular attention to bench contact, the direction of resistance and the hand or foot holding the load. After reviewing the output, copy the changed files into `WorkingOut/Resources/ExerciseAnimations`, then run the checks.

```sh
python3 -B scripts/run_workout_statistics_checks.py --output "$(mktemp -d)"
```

The renderer checks joint reach and continuity, including the loop boundary. `FormChecks.hpp` also tests foot orientation and movement-specific landmarks such as front-rack elbows, box clearance and contact with the rear support in a Bulgarian split squat. These checks catch regressions in the rig. Visually review each change for timing, exercise identity and form.

`Validate.swift` checks the catalog, built-in templates, aliases, equipment overrides, placeholders, bundled file names and decoded frames. It runs in the host checks above. Use `WorkingOutUITests/ExerciseCatalogPickerUITests` to check the picker, template, live workout, pause and resume. Repeat with Reduce Motion enabled.

## Add a movement

1. Register the motion in the relevant movement header. The arguments to `add` are the resource name, frame count, delay in centiseconds, starting phase and pose function. Scene coordinates are in centimeters. X is forward, Y is lateral and Z is up. Keep angles in degrees and the phase periodic over [0, 1).
2. Pick the camera in the pose function. The renderer fits a single view around all phases of the movement. The starting phase is also the static poster, so choose a recognizable pose. The articulated figure and equipment are drawn from geometry in `Athlete.hpp` and `Studio.hpp`.
3. Match the file name to a case of `ExerciseIllustrationKey` in `WorkingOut/Data`. Assign catalog entries in `ExerciseCatalogMetadata`. Put distinct custom names and workout-only names in `ExerciseIllustrationKey.named`. These keys are display choices. Keep exercise identity, stored names, logging units and equipment classification unchanged.
4. Add a regression case for any name where swapping the equipment or alias would change the demonstration. An unknown custom name gets a still placeholder. Only apply a workout default when the name leaves the variation open.

## Motion references

The previews use original geometry and choreography. The following references helped distinguish similar movements.

- The [NSCA power clean](https://www.nsca.com/education/articles/kinetic-select/power-clean/) includes a catch. The [kettlebell clean](https://www.strongfirst.com/an-olympic-weightlifting-approach-to-coaching-the-kettlebell-clean/) leads into the rack before the press.
- The [JM press](https://elitefts.com/blogs/training/how-to-perform-the-jm-press-a-step-by-step-guide-from-the-inventor), [three-board press](https://elitefts.com/blogs/training/3-board-press) and [banded speed bench](https://www.westside-barbell.com/blogs/the-blog/the-westside-barbell-speed-bench-training-guide) differ in elbow path, range and equipment.
- The [belt squat](https://www.roguefitness.com/theindex/movement-library/movement-demo-rhino-belt-squat) loads the hips. The [reverse hyper](https://www.westside-barbell.com/blogs/equipment-reviews/scout-hyper) supports the torso while the legs swing.
- The [front squat](https://www.crossfit.com/pro-coach/developing-the-front-squat) keeps the elbows up in the front rack. The [Bulgarian split squat](https://www.acefitness.org/resources/everyone/exercise-library/366/bulgarian-split-squat/) keeps the rear foot elevated.
- [Bird dog](https://www.acefitness.org/resources/everyone/exercise-library/14/bird-dog/) and [dead bug](https://www.acefitness.org/resources/everyone/exercise-library/147/supine-dead-bug/) use opposite arm and leg pairs in different body positions. The [burpee](https://health.clevelandclinic.org/how-to-do-burpee) uses a push-up and a jump.
- The [Arnold press](https://www.strengthlog.com/arnold-press/) rotates through the lift. The [standing dumbbell press](https://cdn.muscleandstrength.com/exercises/standing-dumbbell-press.html) fits the single-pair home workout.
- For general names, Rowing uses a [rowing machine](https://www.concept2.com/training/rowing-technique) and Swimming shows [front crawl](https://www.usms.org/fitness-and-training/articles-and-videos/articles/how-to-swim-freestyle-in-the-pool-or-open-water).
