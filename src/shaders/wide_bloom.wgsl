@group(0) @binding(0) var source: texture_2d<f32>;
@group(0) @binding(1) var linear_sampler: sampler;

struct Out {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) i: u32) -> Out {
    let p = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u)) * 2.0 - 1.0;
    return Out(vec4<f32>(p, 0.0, 1.0), vec2<f32>(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5));
}

fn blur(uv: vec2<f32>, offset: f32) -> vec3<f32> {
    let d = offset / vec2<f32>(textureDimensions(source));
    return 0.25 * (
        textureSample(source, linear_sampler, uv + vec2<f32>(-d.x, -d.y)).rgb
        + textureSample(source, linear_sampler, uv + vec2<f32>(d.x, -d.y)).rgb
        + textureSample(source, linear_sampler, uv + vec2<f32>(-d.x, d.y)).rgb
        + textureSample(source, linear_sampler, uv + vec2<f32>(d.x, d.y)).rgb
    );
}

@fragment
fn fs_down(in: Out) -> @location(0) vec4<f32> {
    return vec4<f32>(blur(in.uv, 1.0), 1.0);
}

@fragment
fn fs_up(in: Out) -> @location(0) vec4<f32> {
    return vec4<f32>(blur(in.uv, 0.75) * 0.8, 1.0); // 0.8 = halo size
}