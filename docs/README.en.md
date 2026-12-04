# Godot Model Footwear

A Godot 4.6 runtime component for pulling shoes and socks off a 3D character. Grab one side, stop halfway, reverse the drag, or let the item come free. Detached items become rigid bodies. The included demo generates its own geometry, materials and skeleton.

![One shoe and sock removed on the procedural demo rig](demo.gif)

## Run the sample

1. Open the repository's project.godot with Godot 4.6.3 Standard. Press F5. No extension or asset download is required.
2. Drag a brown shoe with the left mouse button or a finger. Release halfway and grab it again. Double-tap to trigger automatic removal.
3. Remove the shoe before dragging the teal sock on that side. Pull a detached item back to its original foot to refit it. The four buttons toggle left and right shoes and socks. The button below resets the outfit.

## Integrate

Copy the entire addons/model_footwear folder into your project. It contains runtime scripts and does not require an editor plugin. Follow [the sample host](../demo/main.gd) for setup order and the [item policy](../demo/sample_policy.gd) for visibility and lock checks.

- Use meters, Y up, six lower-limb joints and preferably toe joints. The sample maps thighL, shinL and footL plus their R counterparts. A mesh needs an actual foot beneath the garment.
- Register each removable mesh with the picker using its wardrobe ID. Register bare skin as an occluder. Invalidate pose caches after changing bones, morphs or visibility.
- Forward pointer press, motion and release to hand.begin, hand.move and hand.finish. Cancel on focus loss. Query split.wearing with 1 for left and -1 for right. Paired tights use 0.
- Provide ground collision on layer **value 8** and call dispose when unloading the character. Run queue_warmup after registration. The first drag can trigger synchronous preparation if a cached mesh is unavailable.

## Validate

Run `godot --fixed-fps 60 --script res://tests/interaction.gd` from the repository root using a graphics device. Look for `FOOTWEAR_INTERACTION_OK` and a clean exit. The sample exercises low shoes and socks. Validate other topology, heels, tights, custom skinning and transparent materials in your own scene.

[Chinese documentation](../README.md) · [Technical notes and measurement scope](technical-notes.md) · [MIT © 2026 ygz1130](../LICENSE)
