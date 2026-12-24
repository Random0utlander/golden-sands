
struct Uniforms {
    view_proj: mat4x4<f32>,
    time: f32,
    width: f32,
    height: f32,
    padding: f32,
};

@group(0) @binding(0)
var<uniform> u: Uniforms;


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
};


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

    let id = f32(instance_index);

    let particle_index = instance_index + 1u;

    let hx = radical_inverse(particle_index, 2u);
    let hy = radical_inverse(particle_index, 3u);
    let hz = radical_inverse(particle_index, 7u);


    // ------------------------------------------------
    // 1. MULTIPLE INDEPENDENT PARTICLE STREAMS
    // ------------------------------------------------

    // 20% ambient dust.
    // 80% distributed across four main streams.

    let population = particle_index % 5u;

   
    let base_x = (hx - 0.5) * 28.0;
    let base_y = (hy - 0.5) * 15.0;

    // Three depth layers:
    // 0 = foreground
    // 1 = middle ground
    // 2 = distant background

    var depth_layer = 1u;
    var base_z = 0.0;

    let depth_roll = hash(id + 701.0);

    if (population == 0u) {

        // Ambient dust is mostly distant.
        if (depth_roll < 0.72) {
            depth_layer = 2u;
            base_z = -19.0 + hz * 6.0;
        } else {
            depth_layer = 1u;
            base_z = -8.0 + hz * 6.0;
        }

    } else {

        // Main streams have a few foreground grains,
        // a dominant middle layer and some distant grains.
        if (depth_roll < 0.006) {
            depth_layer = 0u;
            base_z = 2.0 + hz * 3.0;
        } else if (depth_roll < 0.82) {
            depth_layer = 1u;
            base_z = -8.0 + hz * 6.0;
        } else {
            depth_layer = 2u;
            base_z = -19.0 + hz * 6.0;
        }
    }

    // Mutable particle position.
    var base: vec3<f32>;

    if (population == 0u) {

        // Ambient dust: wide 3D distribution.
        base = vec3<f32>(
            base_x,
            base_y,
            base_z
        );

    } else {

        // Four independent streams.
        let stream_id = f32(population - 1u);

        // Separate each stream spatially.
        let stream_offset = stream_id - 1.5;

        // Each stream has its own curved trajectory.
        let curve_a = sin(
            base_x * 0.22
            + base_z * 0.16
            + stream_id * 1.7
        );

        let curve_b = cos(
            base_z * 0.31
            + stream_id * 2.4
        );

        let curve_c = sin(
            base_x * 0.13
            - base_z * 0.25
            + stream_id * 1.1
        );

        // Build the stream center.
        let center_y =
            curve_a * 1.8
            + curve_b * 0.8
            + stream_offset * 2.2;

        let center_x =
            curve_c * 1.2
            + stream_offset * 0.95;

        let center_z =
            base_z
            + sin(base_x * 0.18 + stream_id) * 1.2;

        // Concentrate particles around their stream.
        // Each stream has a slightly different width.
        let stream_width =
            0.75 + hash(id + 301.0) * 1.1;

        base = vec3<f32>(
            base_x + center_x
                + (hx - 0.5) * stream_width,

            center_y
                + (hy - 0.5) * stream_width * 2.0,

            center_z
                + (hz - 0.5) * 1.4
        );
    }

   
    // ------------------------------------------------
    // 2. COHERENT THREE-DIMENSIONAL FLOW FIELD
    // ------------------------------------------------

    
    // ------------------------------------------------
    // STREAM-SPECIFIC ANIMATION PARAMETERS
    // ------------------------------------------------

    let t = u.time;

    // Ambient dust uses slower movement.
    var stream_speed = 0.65;
    var flow_strength = 0.65;
    var swirl_strength = 0.65;
    var turbulence_strength = 0.12;

    // Each main stream receives its own dynamics.
    if (population != 0u) {
        let stream_id = f32(population - 1u);

        stream_speed = 0.75 + stream_id * 0.16;

        flow_strength =
            0.85 + hash(stream_id + 401.0) * 0.45;

        swirl_strength =
            0.45 + hash(stream_id + 501.0) * 0.65;

        turbulence_strength =
            0.08 + hash(stream_id + 601.0) * 0.12;
    }
    
    flow_strength *= 0.5;
    turbulence_strength *= 0.6;
    
    let stream_time = t * stream_speed;


    // Large-scale domain warping.
    // These waves bend the entire particle volume.
    
    let warp_x = sin(
        base.z * 0.32
        + base.y * 0.28
        + stream_time * 0.22
    );

    let warp_y = cos(
        base.x * 0.25
        - base.z * 0.24
        - stream_time * 0.18
    );

    let warp_z = sin(
        base.x * 0.18
        + base.y * 0.36
        + stream_time * 0.15
    );


    // Create a warped coordinate system.
    let q = base + vec3<f32>(
        warp_x * 1.8,
        warp_y * 1.5,
        warp_z * 1.2
    );

    // Main flowing ribbon pattern.
    let phase = q.x * 0.30
    + q.z * 0.42
    + sin(q.y * 0.38 + stream_time * 0.18) * 0.8;

    // Multiple overlapping ridges.
    let ridge_a = sin(phase * 1.4);
    let ridge_b = sin(phase * 2.3 + q.y * 0.35);
    let ridge_c = cos(phase * 0.65 - q.z * 0.25);

    // Flowing displacement.
    
    let flow = vec3<f32>(
        ridge_b * 0.65 + warp_y * 0.35,
        ridge_a * 1.8 + ridge_c * 0.7,
        ridge_c * 1.1 + warp_x * 0.4
    ) * flow_strength;

    // Secondary rotational motion.
    let swirl_phase = q.x * 0.20
    - q.z * 0.28
    + stream_time * 0.12;

    let swirl = vec3<f32>(
        cos(swirl_phase + q.y * 0.18),
        sin(swirl_phase) * 0.45,
        sin(swirl_phase + q.x * 0.12)
    );

    // Fine detail, kept subtle.
    
    let turbulence = vec3<f32>(
        sin(q.y * 1.7 + stream_time * 0.55),
        cos(q.x * 1.5 - stream_time * 0.48),
        sin(q.z * 1.4 + stream_time * 0.42)
    ) * turbulence_strength;

    let world_position =
    base
    + flow
    + swirl * swirl_strength
    + turbulence;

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
    let focus_distance = 15.0;

    let grain_radius = max(particle_size, 0.5) * pixel_scale;
    let blur_radius = min(abs(depth - focus_distance) / depth * 5.0, 10.0) * pixel_scale;
    let radius = max(grain_radius + blur_radius, 1.25);
    let coverage = pow(grain_radius / radius, 2.0);

    let corner = corners[vertex_index];
    let pixel_offset = corner * radius * vec2<f32>(2.0 / u.width, 2.0 / u.height);

    clip_position.x += pixel_offset.x * clip_position.w;
    clip_position.y += pixel_offset.y * clip_position.w;

    var out: VertexOutput;
    out.position = clip_position;
    out.local = corner;
    out.view_depth = depth;
    out.radius_px = radius;
    out.blur_mix = blur_radius / radius;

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
        * sparkle_boost * coverage;

    out.alpha = mix(
        0.9,
        0.35,
        depth_factor
    ) * population_alpha;

    return out;
}


struct ParticleFragmentOutput {
    @location(0) color: vec4<f32>,
    @location(1) depth: vec4<f32>,
};

@fragment
fn fs_main(in: VertexOutput) -> ParticleFragmentOutput {

    let distance = length(in.local);
    let feather = clamp(max(1.5 / in.radius_px, in.blur_mix * 0.7), 0.0, 1.0);
    let edge = 1.0 - smoothstep(1.0 - feather, 1.0, distance);
    let core = exp(-distance * distance * 12.0) * (1.0 - in.blur_mix);
    let color = in.color * (0.75 + core);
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