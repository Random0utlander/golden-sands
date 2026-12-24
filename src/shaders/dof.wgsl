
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
    return textureLoad(hdr_texture, vec2<i32>(in.position.xy), 0);
}