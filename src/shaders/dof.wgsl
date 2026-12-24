
@group(0) @binding(0)
var hdr_texture: texture_2d<f32>;

@group(0) @binding(1)
var depth_texture: texture_2d<f32>;

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
};

// Fullscreen triangle.
@vertex
fn vs_main(
    @builtin(vertex_index) vertex_index: u32
) -> VertexOutput {

    let positions = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>( 3.0, -1.0),
        vec2<f32>(-1.0,  3.0)
    );

    var out: VertexOutput;
    out.position = vec4<f32>(
        positions[vertex_index],
        0.0,
        1.0
    );

    return out;
}

// DEPTH OF FIELD
@fragment
fn fs_dof(in: VertexOutput) -> @location(0) vec4<f32> {

    let size = textureDimensions(hdr_texture);
    let pixel = vec2<i32>(in.position.xy);
    let maximum = vec2<i32>(size) - vec2<i32>(1);

    let center_pixel = clamp(
        pixel,
        vec2<i32>(0),
        maximum
    );

    let center_color = textureLoad(
        hdr_texture,
        center_pixel,
        0
    ).rgb;

    let center_depth = textureLoad(
        depth_texture,
        center_pixel,
        0
    ).r;

    // ------------------------------------------------
    // FOCUS SETTINGS
    // ------------------------------------------------

    // Camera-space distance at which particles are sharp.
    let focus_distance = 17.0;

    // Larger values create a wider focus region.
    let focus_range = 12.0;

    let coc = clamp(
        abs(center_depth - focus_distance) / focus_range,
        0.0,
        1.0
    );

    // Avoid unnecessary blur near the focus plane.
    let blur_amount = smoothstep(0.08, 0.65, coc) * 0.85;

    // Blur radius in pixels.
    let radius = i32(round(coc * 5.0));

    if (radius == 0 || blur_amount < 0.001) {
        return vec4<f32>(center_color, 1.0);
    }

    // ------------------------------------------------
    // DEPTH-AWARE BLUR
    // ------------------------------------------------

    var blurred_color = vec3<f32>(0.0);
    var total_weight = 0.0;

    // A compact 3x3 blur kernel.
    for (var y = -1; y <= 1; y++) {
        for (var x = -1; x <= 1; x++) {

            let offset = vec2<i32>(x, y) * radius;

            let sample_pixel = clamp(
                center_pixel + offset,
                vec2<i32>(0),
                maximum
            );

            let sample_color = textureLoad(
                hdr_texture,
                sample_pixel,
                0
            ).rgb;

            let sample_depth = textureLoad(
                depth_texture,
                sample_pixel,
                0
            ).r;

            // Gaussian-like spatial weight.
            let spatial_distance = f32(x * x + y * y);

            let spatial_weight = exp(
                -spatial_distance * 0.75
            );

            // Prevent blur from crossing large depth differences.
            let depth_difference = abs(
                sample_depth - center_depth
            );

            let depth_weight = exp(
                -depth_difference * 0.8
            );

            let weight = spatial_weight * depth_weight;

            blurred_color += sample_color * weight;
            total_weight += weight;
        }
    }

    blurred_color /= max(total_weight, 0.0001);

    let final_color = mix(
        center_color,
        blurred_color,
        blur_amount
    );

    return vec4<f32>(final_color, 1.0);
}
