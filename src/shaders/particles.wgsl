
struct Uniforms {
    view_proj: mat4x4<f32>,
    time: f32,
    width: f32,
    height: f32,
    padding: f32,
    attractor: vec4<f32>,
    attractor_b: vec4<f32>,
    tint: vec4<f32>,
    audio: vec4<f32>,
};

@group(0) @binding(0)
var<uniform> u: Uniforms;

struct Particle { pos: vec4<f32>, vel: vec4<f32> };

@group(0) @binding(1)
var<storage, read> particles: array<Particle>;


// Deterministic pseudo-random number.
fn hash(n: f32) -> f32 {
    return fract(sin(n * 127.1) * 43758.5453);
}


// Halton radical inverse.
fn radical_inverse(index: u32, base: u32) -> f32 {
    var i = index;
    var result = 0.0;
    var fraction = 1.0 / f32(base);

    loop {
        if (i == 0u) {
            break;
        }

        let digit = i % base;
        result += f32(digit) * fraction;

        i = i / base;
        fraction /= f32(base);
    }

    return result;
}


struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) local: vec2<f32>,
    @location(1) color: vec3<f32>,
    @location(2) alpha: f32,
    @location(3) view_depth: f32,
    @location(4) radius_px: f32,
    @location(5) blur_mix: f32,
    @location(6) stretch: f32,
};

const STREAM_COUNT: u32 = 3u;

struct Stream {
    p0: vec3<f32>,  // start
    p1: vec3<f32>,  // pulls the first half
    p2: vec3<f32>,  // pulls the second half
    p3: vec3<f32>,  // end
    width: f32,     // thickness
    speed: f32,     // trips along the curve per second
    twist: f32,     // turns around its own axis
    wave: f32,      // ripple size
    swirl: f32,     // corkscrew radius (0 = off)
};

// EDIT SHAPES HERE. x: left/right, y: down/up, z: far/near.
fn get_stream(i: u32) -> Stream {
    var streams = array<Stream, 3>(
        Stream(vec3(-20.0, -4.0, -6.0), vec3(-7.0, 6.0, -3.0),
               vec3(5.0, -6.0, -7.0), vec3(20.0, 3.0, -5.0),
               0.25, 0.030, 3.0, 0.2, 1.8),
        Stream(vec3(-20.0, 5.0, -10.0), vec3(-6.0, 1.0, -8.0),
               vec3(6.0, 8.0, -9.0), vec3(20.0, 6.0, -11.0),
               0.20, 0.022, 2.0, 0.1, 1.0),
        Stream(vec3(-20.0, -7.0, -5.0), vec3(-8.0, -3.0, -6.0),
               vec3(8.0, -8.0, -4.0), vec3(20.0, -4.0, -6.0),
               0.20, 0.038, 4.0, 0.1, 0.8),
    );
    return streams[i];
}

// Integer hash, returns 0..1.
fn rnd(n: u32) -> f32 {
    let s = n * 747796405u + 2891336453u;
    let w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return f32((w >> 22u) ^ w) / 4294967295.0;
}


@vertex
fn vs_main(
    @builtin(vertex_index) vertex_index: u32,
    @builtin(instance_index) instance_index: u32
) -> VertexOutput {

    let corners = array<vec2<f32>, 6>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>( 1.0, -1.0),
        vec2<f32>( 1.0,  1.0),

        vec2<f32>(-1.0, -1.0),
        vec2<f32>( 1.0,  1.0),
        vec2<f32>(-1.0,  1.0)
    );
    let g = particles[instance_index];
    let id = f32(instance_index);

    var population = 1u;
    if (instance_index % 8u == 0u) { population = 0u; }
    var depth_layer = 1u;
    var grain_scale = 0.6;

    // A travelling wave that moves neighbouring grains together.
    let phase = g.pos.x * 0.25 + g.pos.z * 0.15 - u.time * 2.0;
    let swell = vec3<f32>(0.0, sin(phase) * 1.4, cos(phase) * 0.6) * u.audio.w;
    let world_position = g.pos.xyz + swell;
    let end_fade = smoothstep(0.0, 1.0, g.vel.w) * clamp(g.pos.w, 0.0, 1.0);

    // Fast grains glow more, and a few glint.
   // Each grain is a flat flake, slowly tumbling.
    let spin = u.time * (0.5 + 1.5 * hash(id + 5.0));
    let a = hash(id + 6.0) * 6.283 + spin;
    let b = hash(id + 7.0) * 6.283 + spin * 0.7;
    let flake = vec3<f32>(sin(b) * cos(a), sin(b) * sin(a), cos(b));

    // It flashes when it mirrors the light into the camera.
    let to_camera = normalize(vec3<f32>(0.0, 2.5, 10.0) - world_position);
    let light_dir = normalize(vec3<f32>(-0.4, 0.7, 0.6));
    let halfway = normalize(light_dir + to_camera);
    let facing = abs(dot(flake, halfway));
    let glint = pow(facing, 80.0);

    // Soft shading between flashes gives the sand some grain.
    var light = (0.35 + min(length(g.vel.xyz) * 0.07, 0.6))
        * (0.6 + 0.8 * facing * facing);
    
    // ------------------------------------------------
    // 3. PERSPECTIVE PROJECTION
    // ------------------------------------------------

    var clip_position =
        u.view_proj * vec4<f32>(world_position, 1.0);

    // Keep particles facing the camera.
    // Particle size decreases with distance.
    let depth = max(clip_position.w, 0.5);

    

    let size_random = hash(id + 3.0);

    // Base size varies between grains.
    var size_multiplier = 1.0;

    // Ambient dust.
    if (population == 0u) {
        size_multiplier = 0.45;
    }

    // Main sand formations.
    else {
        size_multiplier = 0.75 + size_random * 0.8;
    }

    // Depth-specific particle sizes.
    if (depth_layer == 0u) {
        // Foreground grains.
        size_multiplier *= 0.85;
    }
    else if (depth_layer == 2u) {
        // Distant dust and grains.
        size_multiplier *= 0.55;
    }

    // Occasional larger grains in the main formations.
    let large_grain = hash(id + 44.0);

    if (population != 0u && large_grain > 0.985) {
        size_multiplier *= 1.8;
    }

    let particle_size =
        (0.55 + pow(size_random, 2.5) * 2.5)
        * size_multiplier
        * (9.0 / depth);

    
    let pixel_scale = u.height / 1080.0;
    let focus_distance = 16.0;

    let grain_radius = max(particle_size * grain_scale, 0.5) * pixel_scale;
    let blur_radius = min(abs(depth - focus_distance) / depth * 5.0, 10.0) * pixel_scale;
    let radius = max(grain_radius + blur_radius, 1.25);
    let coverage = pow(grain_radius / radius, 2.0);

    let SHUTTER = 0.020;   // seconds of motion; higher = longer streaks

    // Where the grain was a moment ago, to get its motion in pixels.
    let previous = u.view_proj * vec4<f32>(world_position - g.vel.xyz * SHUTTER, 1.0);
    let screen = vec2<f32>(u.width, u.height) * 0.5;
    let delta = (clip_position.xy / clip_position.w
        - previous.xy / max(previous.w, 0.1)) * screen;

    let len = length(delta);
    var dir = vec2<f32>(1.0, 0.0);
    if (len > 0.001) {
        dir = delta / len;
    }
    let across = vec2<f32>(-dir.y, dir.x);
    // The first 6 px of motion don't streak at all.
    let half_len = min(max(len - 6.0, 0.0) * 0.5, 14.0) * pixel_scale;

    let corner = corners[vertex_index];
    let pixel_offset = dir * (corner.x * (radius + half_len) - half_len)
        + across * (corner.y * radius);
    let ndc_offset = pixel_offset / screen;

    clip_position.x += ndc_offset.x * clip_position.w;
    clip_position.y += ndc_offset.y * clip_position.w;

    var out: VertexOutput;
    out.position = clip_position;
    out.local = corner;
    out.view_depth = depth;
    out.radius_px = radius;
    out.blur_mix = blur_radius / radius;
    out.stretch = (radius + half_len) / radius;

    // ------------------------------------------------
    // 4. GOLDEN PARTICLE APPEARANCE
    // ------------------------------------------------

    let variation = hash(id + 17.0);
    let sparkle = pow(hash(id + 91.0), 8.0);

    let gold = vec3<f32>(
        0.75 + variation * 0.25,
        0.40 + variation * 0.32,
        0.08 + variation * 0.16
    );

    
    // ------------------------------------------------
    // 4. ATMOSPHERIC DEPTH
    // ------------------------------------------------

    // Normalize camera distance.
    // Our particle volume is approximately 9-28 units away.
    let depth_factor = clamp(
        (depth - 8.0) / 22.0,
        0.0,
        1.0
    );

    // Foreground particles are brighter.
    let foreground_glow = mix(
        1.35,
        0.55,
        depth_factor
    );

    // Background particles shift towards darker amber.
    let deep_gold = vec3<f32>(
        0.48,
        0.22,
        0.045
    );

    let atmospheric_gold = mix(
        gold,
        deep_gold,
        depth_factor * 0.65
    );

    // Preserve occasional bright sparkles.
    let sparkle_strength = mix(
        1.7,
        0.65,
        depth_factor
    );

    

    var population_brightness = 1.0;
    var population_alpha = 1.0;

    // Ambient dust.
    if (population == 0u) {
        population_brightness = 0.38;
        population_alpha = 0.45;
    }
    // Main sand streams.
    else {
        population_brightness = 1.15;
        population_alpha = 1.0;
    }

    // Depth-specific appearance.
    if (depth_layer == 0u) {
        // Foreground grains.
        population_brightness *= 0.85;
        population_alpha *= 0.65;
    }
    else if (depth_layer == 2u) {
        // Distant grains are dimmer and more atmospheric.
        population_brightness *= 0.48;
        population_alpha *= 0.55;
    }

    // Rare bright sparkles.
    let sparkle_roll = hash(id + 203.0);

    var sparkle_boost = 1.0;

    if (population != 0u && sparkle_roll > 0.985) {
        sparkle_boost = 2.8;
    }

    out.color = atmospheric_gold
        * (0.8 + sparkle * sparkle_strength)
        * foreground_glow
        * population_brightness
        * sparkle_boost * coverage * light;

    let GLINT = 5.0;   // flash strength
    out.color += vec3<f32>(1.0, 0.82, 0.48) * glint * GLINT * coverage;
    out.color *= u.tint.rgb * u.tint.a;
    // Beat sparkles: more grains flash, and brighter, on bass hits.
    let BEAT_GLINT = 3.0;                 // flash brightness
    let beat = pow(u.audio.x, 7.0);        // ignores soft bass, keeps the hits
    let wide_glint = pow(facing, 50.0);    // lower = more grains flash
    out.color += vec3<f32>(1.0, 0.85, 0.5) * wide_glint * beat
        * BEAT_GLINT * coverage * u.tint.a;
   // Darker between beats, much brighter on them.
    let ripple = 0.5 + 0.5 * sin(phase);
    out.color *= 0.9 + u.audio.x * (0.15+ 0.3* ripple);
    out.color += vec3<f32>(1.0, 0.82, 0.48) * glint * u.audio.z * 3.0 * coverage * u.tint.a;

    out.alpha = mix(
        0.9,
        0.35,
        depth_factor
    ) * population_alpha * end_fade;

    return out;
}


struct ParticleFragmentOutput {
    @location(0) color: vec4<f32>,
    @location(1) depth: vec4<f32>,
};

@fragment
fn fs_main(in: VertexOutput) -> ParticleFragmentOutput {

    let along = max(abs(in.local.x) * in.stretch - (in.stretch - 1.0), 0.0);
    let distance = length(vec2<f32>(along, in.local.y));
    let fade = pow(1.0 / (1.0 + 1.27 * (in.stretch - 1.0)), 0.7);
    let feather = clamp(max(1.5 / in.radius_px, in.blur_mix * 0.7), 0.0, 1.0);
    let edge = 1.0 - smoothstep(1.0 - feather, 1.0, distance);
    let core = exp(-distance * distance * 12.0) * (1.0 - in.blur_mix);
    let color = in.color * (0.75 + core) * fade;
    let alpha = edge * in.alpha;

    var out: ParticleFragmentOutput;

    out.color = vec4<f32>(color, alpha);

    // Ignore nearly transparent particle edges.
    if (alpha < 0.01) {
        discard;
    }

    // Store camera-space depth.
    out.depth = vec4<f32>(
        in.view_depth,
        in.view_depth,
        in.view_depth,
        1.0
    );

    return out;
}