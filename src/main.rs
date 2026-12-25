use std::sync::Arc;
use std::time::Instant;

use bytemuck::{Pod, Zeroable};
use glam::{Mat4, Vec3};
use wgpu::util::DeviceExt;
use winit::{
    application::ApplicationHandler,
    dpi::PhysicalSize,
    event::{ElementState, MouseButton, WindowEvent},
    event_loop::{ActiveEventLoop, ControlFlow, EventLoop},
    window::{Window, WindowId},
};

mod wide_bloom;

const PARTICLE_COUNT: u32 = 600_000;
const HDR_FORMAT: wgpu::TextureFormat = wgpu::TextureFormat::Rgba16Float;

#[repr(C)]
#[derive(Clone, Copy, Pod, Zeroable)]
struct Uniforms {
    view_proj: [[f32; 4]; 4],
    time: f32,
    width: f32,
    height: f32,
    padding: f32,
    attractor: [f32; 4], // xyz = vortex centre, w = strength
}

struct State {
    window: Arc<Window>,
    surface: wgpu::Surface<'static>,
    device: wgpu::Device,
    queue: wgpu::Queue,
    config: wgpu::SurfaceConfiguration,

    // Particle rendering.
    pipeline: wgpu::RenderPipeline,
    bind_group: wgpu::BindGroup,
    uniform_buffer: wgpu::Buffer,

    // Depth buffer.
    depth_texture: wgpu::Texture,
    depth_view: wgpu::TextureView,

    // Particle depth map (color-encoded camera depth).
    _depth_map_texture: wgpu::Texture,
    depth_map_view: wgpu::TextureView,

    // Depth of field render target.
    dof_texture: wgpu::Texture,
    dof_view: wgpu::TextureView,

    // Depth of field pipeline.
    dof_pipeline: wgpu::RenderPipeline,
    dof_bind_group_layout: wgpu::BindGroupLayout,
    dof_bind_group: wgpu::BindGroup,

    // HDR render target.
    hdr_texture: wgpu::Texture,
    hdr_view: wgpu::TextureView,

    // Bloom textures (half resolution).
    bloom_a_texture: wgpu::Texture,
    bloom_a_view: wgpu::TextureView,
    bloom_b_texture: wgpu::Texture,
    bloom_b_view: wgpu::TextureView,

    // Bloom pipelines.
    bloom_extract_pipeline: wgpu::RenderPipeline,
    bloom_blur_h_pipeline: wgpu::RenderPipeline,
    bloom_blur_v_pipeline: wgpu::RenderPipeline,

    wide_bloom: wide_bloom::WideBloom,

    // Final composite pipeline.
    composite_pipeline: wgpu::RenderPipeline,

    // Texture layouts.
    composite_bind_group_layout: wgpu::BindGroupLayout,
    bloom_composite_bind_group_layout: wgpu::BindGroupLayout,

    // Bloom bind groups.
    bloom_extract_bind_group: wgpu::BindGroup,
    bloom_blur_a_bind_group: wgpu::BindGroup,
    bloom_blur_b_bind_group: wgpu::BindGroup,

    compute_pipeline: wgpu::ComputePipeline,
    compute_bind_group: wgpu::BindGroup,

    // Final composite bind groups.
    composite_hdr_bind_group: wgpu::BindGroup,
    composite_bind_group: wgpu::BindGroup,

    start_time: Instant,
    cursor: (f32, f32),
    mouse_down: bool,
    center: Vec3,
    pull: f32,
    last_frame: Instant,
}

// ------------------------------------------------------------
// TEXTURE HELPERS
// ------------------------------------------------------------

fn create_depth_texture(
    device: &wgpu::Device,
    config: &wgpu::SurfaceConfiguration,
) -> (wgpu::Texture, wgpu::TextureView) {
    let texture = device.create_texture(&wgpu::TextureDescriptor {
        label: Some("Golden Sands Depth Texture"),
        size: wgpu::Extent3d {
            width: config.width,
            height: config.height,
            depth_or_array_layers: 1,
        },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format: wgpu::TextureFormat::Depth32Float,
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
        view_formats: &[],
        texture_binding_view_dimension: None,
    });

    let view = texture.create_view(&wgpu::TextureViewDescriptor::default());

    (texture, view)
}

fn create_depth_map_texture(
    device: &wgpu::Device,
    config: &wgpu::SurfaceConfiguration,
) -> (wgpu::Texture, wgpu::TextureView) {
    let texture = device.create_texture(&wgpu::TextureDescriptor {
        label: Some("Golden Sands Particle Depth Map"),
        size: wgpu::Extent3d {
            width: config.width,
            height: config.height,
            depth_or_array_layers: 1,
        },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format: HDR_FORMAT,
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TEXTURE_BINDING,
        view_formats: &[],
        texture_binding_view_dimension: None,
    });

    let view = texture.create_view(&wgpu::TextureViewDescriptor::default());

    (texture, view)
}

fn create_hdr_texture(
    device: &wgpu::Device,
    config: &wgpu::SurfaceConfiguration,
) -> (wgpu::Texture, wgpu::TextureView) {
    let texture = device.create_texture(&wgpu::TextureDescriptor {
        label: Some("Golden Sands HDR Texture"),
        size: wgpu::Extent3d {
            width: config.width,
            height: config.height,
            depth_or_array_layers: 1,
        },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format: HDR_FORMAT,
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TEXTURE_BINDING,
        view_formats: &[],
        texture_binding_view_dimension: None,
    });

    let view = texture.create_view(&wgpu::TextureViewDescriptor::default());

    (texture, view)
}

fn create_dof_texture(
    device: &wgpu::Device,
    config: &wgpu::SurfaceConfiguration,
) -> (wgpu::Texture, wgpu::TextureView) {
    let texture = device.create_texture(&wgpu::TextureDescriptor {
        label: Some("Golden Sands Depth of Field Texture"),
        size: wgpu::Extent3d {
            width: config.width,
            height: config.height,
            depth_or_array_layers: 1,
        },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format: HDR_FORMAT,
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TEXTURE_BINDING,
        view_formats: &[],
        texture_binding_view_dimension: None,
    });

    let view = texture.create_view(&wgpu::TextureViewDescriptor::default());

    (texture, view)
}

fn create_bloom_texture(
    device: &wgpu::Device,
    config: &wgpu::SurfaceConfiguration,
    label: &'static str,
) -> (wgpu::Texture, wgpu::TextureView) {
    let texture = device.create_texture(&wgpu::TextureDescriptor {
        label: Some(label),
        size: wgpu::Extent3d {
            width: config.width.div_ceil(2).max(1),
            height: config.height.div_ceil(2).max(1),
            depth_or_array_layers: 1,
        },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format: HDR_FORMAT,
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TEXTURE_BINDING,
        view_formats: &[],
        texture_binding_view_dimension: None,
    });

    let view = texture.create_view(&wgpu::TextureViewDescriptor::default());

    (texture, view)
}

// ------------------------------------------------------------
// BIND GROUP HELPERS
// ------------------------------------------------------------

fn create_texture_bind_group_layout(
    device: &wgpu::Device,
    label: &'static str,
) -> wgpu::BindGroupLayout {
    device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
        label: Some(label),
        entries: &[wgpu::BindGroupLayoutEntry {
            binding: 0,
            visibility: wgpu::ShaderStages::FRAGMENT,
            ty: wgpu::BindingType::Texture {
                sample_type: wgpu::TextureSampleType::Float { filterable: false },
                view_dimension: wgpu::TextureViewDimension::D2,
                multisampled: false,
            },
            count: None,
        }],
    })
}

fn create_texture_bind_group(
    device: &wgpu::Device,
    layout: &wgpu::BindGroupLayout,
    view: &wgpu::TextureView,
    label: &'static str,
) -> wgpu::BindGroup {
    device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some(label),
        layout,
        entries: &[wgpu::BindGroupEntry {
            binding: 0,
            resource: wgpu::BindingResource::TextureView(view),
        }],
    })
}
fn create_dof_bind_group_layout(device: &wgpu::Device) -> wgpu::BindGroupLayout {
    device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
        label: Some("DoF Texture Layout"),
        entries: &[
            wgpu::BindGroupLayoutEntry {
                binding: 0,
                visibility: wgpu::ShaderStages::FRAGMENT,
                ty: wgpu::BindingType::Texture {
                    sample_type: wgpu::TextureSampleType::Float { filterable: false },
                    view_dimension: wgpu::TextureViewDimension::D2,
                    multisampled: false,
                },
                count: None,
            },
            wgpu::BindGroupLayoutEntry {
                binding: 1,
                visibility: wgpu::ShaderStages::FRAGMENT,
                ty: wgpu::BindingType::Texture {
                    sample_type: wgpu::TextureSampleType::Float { filterable: false },
                    view_dimension: wgpu::TextureViewDimension::D2,
                    multisampled: false,
                },
                count: None,
            },
        ],
    })
}

fn create_dof_bind_group(
    device: &wgpu::Device,
    layout: &wgpu::BindGroupLayout,
    hdr_view: &wgpu::TextureView,
    depth_view: &wgpu::TextureView,
) -> wgpu::BindGroup {
    device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("DoF Input Textures"),
        layout,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: wgpu::BindingResource::TextureView(hdr_view),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: wgpu::BindingResource::TextureView(depth_view),
            },
        ],
    })
}
// ------------------------------------------------------------
// FULLSCREEN PIPELINE HELPER
// ------------------------------------------------------------

fn create_fullscreen_pipeline(
    device: &wgpu::Device,
    shader: &wgpu::ShaderModule,
    layout: &wgpu::PipelineLayout,
    target_format: wgpu::TextureFormat,
    fragment_entry: &'static str,
    label: &'static str,
) -> wgpu::RenderPipeline {
    device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
        label: Some(label),
        layout: Some(layout),

        vertex: wgpu::VertexState {
            module: shader,
            entry_point: Some("vs_main"),
            compilation_options: Default::default(),
            buffers: &[],
        },

        fragment: Some(wgpu::FragmentState {
            module: shader,
            entry_point: Some(fragment_entry),
            compilation_options: Default::default(),
            targets: &[Some(wgpu::ColorTargetState {
                format: target_format,
                blend: None,
                write_mask: wgpu::ColorWrites::ALL,
            })],
        }),

        primitive: wgpu::PrimitiveState {
            topology: wgpu::PrimitiveTopology::TriangleList,
            ..Default::default()
        },

        depth_stencil: None,
        multisample: Default::default(),
        multiview_mask: None,
        cache: None,
    })
}

// ------------------------------------------------------------
// CAMERA
// ------------------------------------------------------------

fn camera_view_projection(width: u32, height: u32) -> [[f32; 4]; 4] {
    let eye = Vec3::new(0.0, 2.5, 10.0);
    let target = Vec3::new(0.0, 0.0, -7.0);

    let view = Mat4::look_at_rh(eye, target, Vec3::Y);

    let aspect = width as f32 / height.max(1) as f32;

    let projection = Mat4::perspective_rh(55.0_f32.to_radians(), aspect, 0.1, 100.0);

    (projection * view).to_cols_array_2d()
}

// ------------------------------------------------------------
// STATE
// ------------------------------------------------------------

impl State {
    async fn new(window: Arc<Window>) -> Self {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());

        let surface = instance
            .create_surface(window.clone())
            .expect("Failed to create surface");

        let adapter = instance
            .request_adapter(&wgpu::RequestAdapterOptions {
                power_preference: wgpu::PowerPreference::HighPerformance,
                compatible_surface: Some(&surface),
                force_fallback_adapter: false,
                ..Default::default()
            })
            .await
            .expect("No compatible GPU found");

        let info = adapter.get_info();

        println!("Using GPU: {}", info.name);
        println!("Backend: {:?}", info.backend);
        println!("Device: {:?}", info.device_type);

        let (device, queue) = adapter
            .request_device(&wgpu::DeviceDescriptor::default())
            .await
            .expect("Failed to initialize GPU");

        let capabilities = surface.get_capabilities(&adapter);

        let format = capabilities
            .formats
            .iter()
            .copied()
            .find(|f| {
                matches!(
                    f,
                    wgpu::TextureFormat::Bgra8UnormSrgb | wgpu::TextureFormat::Rgba8UnormSrgb
                )
            })
            .unwrap_or(capabilities.formats[0]);

        let size = window.inner_size();

        let config = wgpu::SurfaceConfiguration {
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
            format,
            width: size.width.max(1),
            height: size.height.max(1),
            present_mode: wgpu::PresentMode::AutoVsync,
            alpha_mode: capabilities.alpha_modes[0],
            view_formats: vec![],
            desired_maximum_frame_latency: 2,
            color_space: wgpu::SurfaceColorSpace::Auto,
        };

        surface.configure(&device, &config);

        // ----------------------------------------------------
        // CREATE RENDER TARGETS
        // ----------------------------------------------------

        let (depth_texture, depth_view) = create_depth_texture(&device, &config);

        let (hdr_texture, hdr_view) = create_hdr_texture(&device, &config);

        let (depth_map_texture, depth_map_view) = create_depth_map_texture(&device, &config);

        let (dof_texture, dof_view) = create_dof_texture(&device, &config);

        let (bloom_a_texture, bloom_a_view) =
            create_bloom_texture(&device, &config, "Bloom Texture A");

        let (bloom_b_texture, bloom_b_view) =
            create_bloom_texture(&device, &config, "Bloom Texture B");

        // ----------------------------------------------------
        // PARTICLE UNIFORMS
        // ----------------------------------------------------

        let uniforms = Uniforms {
            view_proj: camera_view_projection(config.width, config.height),
            time: 0.0,
            width: config.width as f32,
            height: config.height as f32,
            padding: 0.0,
            attractor: [0.0; 4],
        };

        let uniform_buffer = device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some("Particle Uniforms"),
            contents: bytemuck::bytes_of(&uniforms),
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
        });

        // ----------------------------------------------------
        // PARTICLE BIND GROUP
        // ----------------------------------------------------

        // Starts zeroed, so the shader spawns every grain on frame one.
        let particle_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("Particle State"),
            size: PARTICLE_COUNT as u64 * 32,
            usage: wgpu::BufferUsages::STORAGE,
            mapped_at_creation: false,
        });

        let storage_entry = |visibility, read_only| wgpu::BindGroupLayoutEntry {
            binding: 1,
            visibility,
            ty: wgpu::BindingType::Buffer {
                ty: wgpu::BufferBindingType::Storage { read_only },
                has_dynamic_offset: false,
                min_binding_size: None,
            },
            count: None,
        };

        let compute_layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("Compute Layout"),
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Uniform,
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                },
                storage_entry(wgpu::ShaderStages::COMPUTE, false),
            ],
        });

        let compute_bind_group = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("Compute Bind Group"),
            layout: &compute_layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: particle_buffer.as_entire_binding(),
                },
            ],
        });

        let compute_shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("Simulation Shader"),
            source: wgpu::ShaderSource::Wgsl(include_str!("shaders/simulate.wgsl").into()),
        });

        let compute_pipeline_layout =
            device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: Some("Compute Pipeline Layout"),
                bind_group_layouts: &[Some(&compute_layout)],
                immediate_size: 0,
            });

        let compute_pipeline = device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
            label: Some("Simulation Pipeline"),
            layout: Some(&compute_pipeline_layout),
            module: &compute_shader,
            entry_point: Some("cs_main"),
            compilation_options: Default::default(),
            cache: None,
        });

        let bind_group_layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("Particle Bind Group Layout"),
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::VERTEX | wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Uniform,
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                },
                storage_entry(wgpu::ShaderStages::VERTEX, true),
            ],
        });

        let bind_group = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("Particle Bind Group"),
            layout: &bind_group_layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: particle_buffer.as_entire_binding(),
                },
            ],
        });

        // ----------------------------------------------------
        // PARTICLE SHADER AND PIPELINE
        // ----------------------------------------------------

        let particle_shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("Golden Sands Particle Shader"),
            source: wgpu::ShaderSource::Wgsl(include_str!("shaders/particles.wgsl").into()),
        });

        let particle_pipeline_layout =
            device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: Some("Particle Pipeline Layout"),
                bind_group_layouts: &[Some(&bind_group_layout)],
                immediate_size: 0,
            });

        let pipeline = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
            label: Some("Golden Sands HDR Particle Pipeline"),
            layout: Some(&particle_pipeline_layout),

            vertex: wgpu::VertexState {
                module: &particle_shader,
                entry_point: Some("vs_main"),
                compilation_options: Default::default(),
                buffers: &[],
            },

            fragment: Some(wgpu::FragmentState {
                module: &particle_shader,
                entry_point: Some("fs_main"),
                compilation_options: Default::default(),
                targets: &[
                    // Target 0: HDR particle color.
                    Some(wgpu::ColorTargetState {
                        format: HDR_FORMAT,

                        blend: Some(wgpu::BlendState {
                            color: wgpu::BlendComponent {
                                src_factor: wgpu::BlendFactor::SrcAlpha,
                                dst_factor: wgpu::BlendFactor::One,
                                operation: wgpu::BlendOperation::Add,
                            },
                            alpha: wgpu::BlendComponent {
                                src_factor: wgpu::BlendFactor::One,
                                dst_factor: wgpu::BlendFactor::One,
                                operation: wgpu::BlendOperation::Add,
                            },
                        }),

                        write_mask: wgpu::ColorWrites::ALL,
                    }),
                    // Target 1: Nearest particle depth.
                    Some(wgpu::ColorTargetState {
                        format: HDR_FORMAT,

                        blend: Some(wgpu::BlendState {
                            color: wgpu::BlendComponent {
                                src_factor: wgpu::BlendFactor::One,
                                dst_factor: wgpu::BlendFactor::One,
                                operation: wgpu::BlendOperation::Min,
                            },
                            alpha: wgpu::BlendComponent {
                                src_factor: wgpu::BlendFactor::One,
                                dst_factor: wgpu::BlendFactor::One,
                                operation: wgpu::BlendOperation::Min,
                            },
                        }),

                        write_mask: wgpu::ColorWrites::ALL,
                    }),
                ],
            }),

            primitive: wgpu::PrimitiveState {
                topology: wgpu::PrimitiveTopology::TriangleList,
                ..Default::default()
            },

            depth_stencil: Some(wgpu::DepthStencilState {
                format: wgpu::TextureFormat::Depth32Float,
                depth_write_enabled: Some(false),
                depth_compare: Some(wgpu::CompareFunction::LessEqual),
                stencil: Default::default(),
                bias: Default::default(),
            }),

            multisample: Default::default(),
            multiview_mask: None,
            cache: None,
        });

        // ----------------------------------------------------
        // DEPTH OF FIELD SHADER
        // ----------------------------------------------------

        let dof_shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("Golden Sands DoF Shader"),
            source: wgpu::ShaderSource::Wgsl(include_str!("shaders/dof.wgsl").into()),
        });

        let dof_bind_group_layout = create_dof_bind_group_layout(&device);

        let dof_bind_group =
            create_dof_bind_group(&device, &dof_bind_group_layout, &hdr_view, &depth_map_view);

        let dof_pipeline_layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("DoF Pipeline Layout"),
            bind_group_layouts: &[Some(&dof_bind_group_layout)],
            immediate_size: 0,
        });

        let dof_pipeline = create_fullscreen_pipeline(
            &device,
            &dof_shader,
            &dof_pipeline_layout,
            HDR_FORMAT,
            "fs_dof",
            "Golden Sands Depth of Field Pipeline",
        );

        // ----------------------------------------------------
        // BLOOM SHADER
        // ----------------------------------------------------

        let bloom_shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("Golden Sands Bloom Shader"),
            source: wgpu::ShaderSource::Wgsl(include_str!("shaders/bloom.wgsl").into()),
        });

        // One texture binding for extraction and blur passes.
        let composite_bind_group_layout =
            create_texture_bind_group_layout(&device, "Bloom Source Texture Layout");

        // Separate layout for the bloom input in the final composite.
        let bloom_composite_bind_group_layout =
            create_texture_bind_group_layout(&device, "Bloom Composite Texture Layout");

        // ----------------------------------------------------
        // BLOOM BIND GROUPS
        // ----------------------------------------------------

        let bloom_extract_bind_group = create_texture_bind_group(
            &device,
            &composite_bind_group_layout,
            &dof_view,
            "Bloom HDR Source",
        );

        let bloom_blur_a_bind_group = create_texture_bind_group(
            &device,
            &composite_bind_group_layout,
            &bloom_a_view,
            "Bloom A Source",
        );

        let bloom_blur_b_bind_group = create_texture_bind_group(
            &device,
            &composite_bind_group_layout,
            &bloom_b_view,
            "Bloom B Source",
        );

        let composite_hdr_bind_group = create_texture_bind_group(
            &device,
            &composite_bind_group_layout,
            &dof_view,
            "Composite HDR Source",
        );

        let composite_bind_group = create_texture_bind_group(
            &device,
            &bloom_composite_bind_group_layout,
            &bloom_a_view,
            "Composite Bloom Source",
        );

        // ----------------------------------------------------
        // BLOOM PIPELINE LAYOUT
        // ----------------------------------------------------

        let bloom_pipeline_layout =
            device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: Some("Bloom Pipeline Layout"),
                bind_group_layouts: &[Some(&composite_bind_group_layout)],
                immediate_size: 0,
            });

        // ----------------------------------------------------
        // BLOOM PIPELINES
        // ----------------------------------------------------

        let bloom_extract_pipeline = create_fullscreen_pipeline(
            &device,
            &bloom_shader,
            &bloom_pipeline_layout,
            HDR_FORMAT,
            "fs_extract",
            "Bloom Bright Extraction Pipeline",
        );

        let bloom_blur_h_pipeline = create_fullscreen_pipeline(
            &device,
            &bloom_shader,
            &bloom_pipeline_layout,
            HDR_FORMAT,
            "fs_blur_h",
            "Bloom Horizontal Blur Pipeline",
        );

        let bloom_blur_v_pipeline = create_fullscreen_pipeline(
            &device,
            &bloom_shader,
            &bloom_pipeline_layout,
            HDR_FORMAT,
            "fs_blur_v",
            "Bloom Vertical Blur Pipeline",
        );

        // ----------------------------------------------------
        // FINAL COMPOSITE PIPELINE
        // ----------------------------------------------------

        let composite_pipeline_layout =
            device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: Some("Bloom Composite Pipeline Layout"),
                bind_group_layouts: &[
                    Some(&composite_bind_group_layout),
                    Some(&bloom_composite_bind_group_layout),
                ],
                immediate_size: 0,
            });

        let composite_pipeline = create_fullscreen_pipeline(
            &device,
            &bloom_shader,
            &composite_pipeline_layout,
            format,
            "fs_composite",
            "Golden Sands Bloom Composite Pipeline",
        );

        let wide_bloom = wide_bloom::WideBloom::new(&device, &config, &bloom_a_view);

        Self {
            window,
            surface,
            device,
            queue,
            config,

            pipeline,
            bind_group,
            uniform_buffer,

            dof_pipeline,
            dof_bind_group_layout,
            dof_bind_group,

            depth_texture,
            depth_view,

            hdr_texture,
            hdr_view,

            _depth_map_texture: depth_map_texture,
            depth_map_view,

            dof_texture,
            dof_view,

            bloom_a_texture,
            bloom_a_view,
            bloom_b_texture,
            bloom_b_view,

            bloom_extract_pipeline,
            bloom_blur_h_pipeline,
            bloom_blur_v_pipeline,

            composite_pipeline,

            composite_bind_group_layout,
            bloom_composite_bind_group_layout,

            bloom_extract_bind_group,
            bloom_blur_a_bind_group,
            bloom_blur_b_bind_group,

            composite_hdr_bind_group,
            composite_bind_group,
            wide_bloom,
            compute_pipeline,
            compute_bind_group,

            start_time: Instant::now(),
            cursor: (0.0, 0.0),
            mouse_down: false,
            center: Vec3::new(0.0, 0.0, -7.0),
            pull: 0.0,
            last_frame: Instant::now(),
        }
    }

    // --------------------------------------------------------
    // RESIZE
    // --------------------------------------------------------

    fn resize(&mut self, width: u32, height: u32) {
        if width == 0 || height == 0 {
            return;
        }

        self.config.width = width;
        self.config.height = height;

        self.surface.configure(&self.device, &self.config);

        // Recreate depth target.
        let (depth_texture, depth_view) = create_depth_texture(&self.device, &self.config);

        self.depth_texture = depth_texture;
        self.depth_view = depth_view;

        let (depth_map_texture, depth_map_view) =
            create_depth_map_texture(&self.device, &self.config);

        self._depth_map_texture = depth_map_texture;
        self.depth_map_view = depth_map_view;

        // Recreate HDR target.
        let (hdr_texture, hdr_view) = create_hdr_texture(&self.device, &self.config);

        self.hdr_texture = hdr_texture;
        self.hdr_view = hdr_view;

        // Recreate dof target.
        let (dof_texture, dof_view) = create_dof_texture(&self.device, &self.config);

        self.dof_texture = dof_texture;
        self.dof_view = dof_view;

        // Recreate bloom targets.
        let (bloom_a_texture, bloom_a_view) =
            create_bloom_texture(&self.device, &self.config, "Bloom Texture A");

        let (bloom_b_texture, bloom_b_view) =
            create_bloom_texture(&self.device, &self.config, "Bloom Texture B");

        self.bloom_a_texture = bloom_a_texture;
        self.bloom_a_view = bloom_a_view;

        self.bloom_b_texture = bloom_b_texture;
        self.bloom_b_view = bloom_b_view;

        // Rebuild bind groups for the new texture views.
        let dof_bind_group = create_dof_bind_group(
            &self.device,
            &self.dof_bind_group_layout,
            &self.hdr_view,
            &self.depth_map_view,
        );

        self.dof_bind_group = dof_bind_group;

        let bloom_extract = create_texture_bind_group(
            &self.device,
            &self.composite_bind_group_layout,
            &self.dof_view,
            "Bloom HDR Source",
        );

        let blur_a = create_texture_bind_group(
            &self.device,
            &self.composite_bind_group_layout,
            &self.bloom_a_view,
            "Bloom A Source",
        );

        let blur_b = create_texture_bind_group(
            &self.device,
            &self.composite_bind_group_layout,
            &self.bloom_b_view,
            "Bloom B Source",
        );

        let composite_hdr = create_texture_bind_group(
            &self.device,
            &self.composite_bind_group_layout,
            &self.dof_view,
            "Composite HDR Source",
        );

        let composite_bloom = create_texture_bind_group(
            &self.device,
            &self.bloom_composite_bind_group_layout,
            &self.bloom_a_view,
            "Composite Bloom Source",
        );

        self.bloom_extract_bind_group = bloom_extract;
        self.bloom_blur_a_bind_group = blur_a;
        self.bloom_blur_b_bind_group = blur_b;

        self.composite_hdr_bind_group = composite_hdr;
        self.composite_bind_group = composite_bloom;

        self.wide_bloom
            .resize(&self.device, &self.config, &self.bloom_a_view);
    }

    // --------------------------------------------------------
    // RENDER
    // --------------------------------------------------------

    fn render(&mut self) {
        let elapsed = self.start_time.elapsed().as_secs_f32();

        let dt = self.last_frame.elapsed().as_secs_f32().min(0.05);
        self.last_frame = Instant::now();

        // Gently orbit around the middle of the sand.
        let pivot = Vec3::new(0.0, 0.0, -7.0);
        let sway = Mat4::from_translation(pivot)
            * Mat4::from_rotation_y((elapsed * 0.07).sin() * 0.06)
            * Mat4::from_rotation_x((elapsed * 0.05).sin() * 0.025)
            * Mat4::from_translation(-pivot);

        let base = camera_view_projection(self.config.width, self.config.height);
        let view_proj = (Mat4::from_cols_array_2d(&base) * sway).to_cols_array_2d();

        if self.mouse_down {
            // Cast a ray through the cursor onto the plane z = -7.
            let inverse = Mat4::from_cols_array_2d(&view_proj).inverse();
            let x = 2.0 * self.cursor.0 / self.config.width as f32 - 1.0;
            let y = 1.0 - 2.0 * self.cursor.1 / self.config.height as f32;
            let near = inverse.project_point3(Vec3::new(x, y, 0.0));
            let ray = inverse.project_point3(Vec3::new(x, y, 1.0)) - near;
            let target = near + ray * ((-7.0 - near.z) / ray.z);

            if self.pull < 0.05 {
                self.center = target;
            } else {
                self.center = self.center.lerp(target, 1.0 - (-6.0 * dt).exp());
            }
        }

        // Gather quickly, let go slowly.
        let (goal, rate) = if self.mouse_down {
            (1.0, 1.5)
        } else {
            (0.0, 0.8)
        };
        self.pull += (goal - self.pull) * (1.0 - (-rate * dt).exp());

        let uniforms = Uniforms {
            view_proj,
            time: elapsed,
            width: self.config.width as f32,
            height: self.config.height as f32,
            padding: dt,
            attractor: [self.center.x, self.center.y, self.center.z, self.pull],
        };

        self.queue
            .write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(&uniforms));

        let frame = match self.surface.get_current_texture() {
            wgpu::CurrentSurfaceTexture::Success(frame) => frame,

            wgpu::CurrentSurfaceTexture::Suboptimal(frame) => {
                drop(frame);
                self.resize(self.config.width, self.config.height);
                return;
            }

            wgpu::CurrentSurfaceTexture::Outdated | wgpu::CurrentSurfaceTexture::Lost => {
                self.resize(self.config.width, self.config.height);
                return;
            }

            wgpu::CurrentSurfaceTexture::Timeout | wgpu::CurrentSurfaceTexture::Occluded => return,

            wgpu::CurrentSurfaceTexture::Validation => {
                panic!("GPU surface validation error");
            }
        };

        let surface_view = frame
            .texture
            .create_view(&wgpu::TextureViewDescriptor::default());

        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("Golden Sands Frame Encoder"),
            });

        // ----------------------------------------------------
        // PASS 1: PARTICLES -> HDR
        // ----------------------------------------------------
        {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("Simulation Pass"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.compute_pipeline);
            pass.set_bind_group(0, &self.compute_bind_group, &[]);
            pass.dispatch_workgroups(PARTICLE_COUNT.div_ceil(256), 1, 1);
        }
        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("HDR Particle Render Pass"),

                color_attachments: &[
                    // Attachment 0: HDR particle color.
                    Some(wgpu::RenderPassColorAttachment {
                        view: &self.hdr_view,
                        depth_slice: None,
                        resolve_target: None,

                        ops: wgpu::Operations {
                            load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                            store: wgpu::StoreOp::Store,
                        },
                    }),
                    // Attachment 1: Particle camera depth.
                    Some(wgpu::RenderPassColorAttachment {
                        view: &self.depth_map_view,
                        depth_slice: None,
                        resolve_target: None,

                        ops: wgpu::Operations {
                            load: wgpu::LoadOp::Clear(wgpu::Color {
                                r: 1000.0,
                                g: 1000.0,
                                b: 1000.0,
                                a: 1000.0,
                            }),
                            store: wgpu::StoreOp::Store,
                        },
                    }),
                ],

                depth_stencil_attachment: Some(wgpu::RenderPassDepthStencilAttachment {
                    view: &self.depth_view,

                    depth_ops: Some(wgpu::Operations {
                        load: wgpu::LoadOp::Clear(1.0),
                        store: wgpu::StoreOp::Discard,
                    }),

                    stencil_ops: None,
                }),

                timestamp_writes: None,
                occlusion_query_set: None,
                multiview_mask: None,
            });

            pass.set_pipeline(&self.pipeline);
            pass.set_bind_group(0, &self.bind_group, &[]);
            pass.draw(0..6, 0..PARTICLE_COUNT);
        }

        // ----------------------------------------------------
        // PASS 2: DEPTH OF FIELD -> DOF TEXTURE
        // ----------------------------------------------------

        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("Depth of Field Pass"),

                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &self.dof_view,
                    depth_slice: None,
                    resolve_target: None,

                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                        store: wgpu::StoreOp::Store,
                    },
                })],

                depth_stencil_attachment: None,
                timestamp_writes: None,
                occlusion_query_set: None,
                multiview_mask: None,
            });

            pass.set_pipeline(&self.dof_pipeline);
            pass.set_bind_group(0, &self.dof_bind_group, &[]);

            pass.draw(0..3, 0..1);
        }

        // ----------------------------------------------------
        // PASS 2: BRIGHTNESS EXTRACTION -> BLOOM A
        // ----------------------------------------------------

        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("Bloom Bright Extraction Pass"),

                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &self.bloom_a_view,
                    depth_slice: None,
                    resolve_target: None,

                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                        store: wgpu::StoreOp::Store,
                    },
                })],

                depth_stencil_attachment: None,
                timestamp_writes: None,
                occlusion_query_set: None,
                multiview_mask: None,
            });

            pass.set_pipeline(&self.bloom_extract_pipeline);
            pass.set_bind_group(0, &self.bloom_extract_bind_group, &[]);

            pass.draw(0..3, 0..1);
        }

        // ----------------------------------------------------
        // PASS 3: HORIZONTAL BLUR -> BLOOM B
        // ----------------------------------------------------

        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("Bloom Horizontal Blur Pass"),

                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &self.bloom_b_view,
                    depth_slice: None,
                    resolve_target: None,

                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                        store: wgpu::StoreOp::Store,
                    },
                })],

                depth_stencil_attachment: None,
                timestamp_writes: None,
                occlusion_query_set: None,
                multiview_mask: None,
            });

            pass.set_pipeline(&self.bloom_blur_h_pipeline);
            pass.set_bind_group(0, &self.bloom_blur_a_bind_group, &[]);

            pass.draw(0..3, 0..1);
        }

        // ----------------------------------------------------
        // PASS 4: VERTICAL BLUR -> BLOOM A
        // ----------------------------------------------------

        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("Bloom Vertical Blur Pass"),

                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &self.bloom_a_view,
                    depth_slice: None,
                    resolve_target: None,

                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                        store: wgpu::StoreOp::Store,
                    },
                })],

                depth_stencil_attachment: None,
                timestamp_writes: None,
                occlusion_query_set: None,
                multiview_mask: None,
            });

            pass.set_pipeline(&self.bloom_blur_v_pipeline);
            pass.set_bind_group(0, &self.bloom_blur_b_bind_group, &[]);

            pass.draw(0..3, 0..1);
        }

        self.wide_bloom.encode(&mut encoder);

        // ----------------------------------------------------
        // PASS 5: COMBINE HDR + BLOOM -> WINDOW
        // ----------------------------------------------------

        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("Final Bloom Composite Pass"),

                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &surface_view,
                    depth_slice: None,
                    resolve_target: None,

                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                        store: wgpu::StoreOp::Store,
                    },
                })],

                depth_stencil_attachment: None,
                timestamp_writes: None,
                occlusion_query_set: None,
                multiview_mask: None,
            });

            pass.set_pipeline(&self.composite_pipeline);

            // Group 0: Original HDR image.
            pass.set_bind_group(0, &self.composite_hdr_bind_group, &[]);

            // Group 1: Blurred bloom image.
            pass.set_bind_group(1, &self.composite_bind_group, &[]);

            pass.draw(0..3, 0..1);
        }

        self.queue.submit([encoder.finish()]);

        self.window.pre_present_notify();
        self.queue.present(frame);
    }
}

// ------------------------------------------------------------
// APPLICATION
// ------------------------------------------------------------

#[derive(Default)]
struct App {
    state: Option<State>,
}

impl ApplicationHandler for App {
    fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        if self.state.is_some() {
            return;
        }

        let window = Arc::new(
            event_loop
                .create_window(
                    Window::default_attributes()
                        .with_title("Golden Sands - HDR + Bloom")
                        .with_inner_size(PhysicalSize::new(1280, 720)),
                )
                .expect("Failed to create window"),
        );

        self.state = Some(pollster::block_on(State::new(window)));
    }

    fn window_event(&mut self, event_loop: &ActiveEventLoop, _id: WindowId, event: WindowEvent) {
        let Some(state) = self.state.as_mut() else {
            return;
        };

        match event {
            WindowEvent::CloseRequested => {
                event_loop.exit();
            }

            WindowEvent::Resized(size) => {
                state.resize(size.width, size.height);
            }

            WindowEvent::RedrawRequested => {
                state.render();
            }

            WindowEvent::CursorMoved { position, .. } => {
                state.cursor = (position.x as f32, position.y as f32);
            }

            WindowEvent::MouseInput {
                state: pressed,
                button: MouseButton::Left,
                ..
            } => {
                state.mouse_down = pressed == ElementState::Pressed;
            }

            _ => {}
        }
    }

    fn about_to_wait(&mut self, _event_loop: &ActiveEventLoop) {
        if let Some(state) = &self.state {
            state.window.request_redraw();
        }
    }
}

// ------------------------------------------------------------
// MAIN
// ------------------------------------------------------------

fn main() {
    let event_loop = EventLoop::new().unwrap();

    event_loop.set_control_flow(ControlFlow::Poll);

    let mut app = App::default();

    event_loop.run_app(&mut app).unwrap();
}
