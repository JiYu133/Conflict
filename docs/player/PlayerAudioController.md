# PlayerAudioController

`PlayerAudioController` plays the player breathing sound. `BasePlayer` creates it for human players and Bots after initializing the stamina system.

It creates an `AudioStreamPlayer3D` node at the player's configured eye height, so the human player's breathing remains close to the camera and Bot breathing is spatialized in the world.

- When stamina falls below `StaminaConfig.breath_signal_threshold`, `StaminaSystem.breath_intensity_changed` starts the breathing sample. The sample repeats while stamina stays below the threshold. Its volume and pitch scale with the signal intensity. Regaining stamina above the threshold stops playback.
- Exhaustion cough playback is disabled.
- Death and revival stop the breathing sound.

The audio resource is `assets/audio/player/player_breath_a.wav`.
