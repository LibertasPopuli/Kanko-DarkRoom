//! wgpu ile işleme: her platformda aynı shader.
use crate::settings::Params;
use std::sync::OnceLock;

pub struct Gpu {
    device: wgpu::Device,
    queue: wgpu::Queue,
    pipeline: wgpu::RenderPipeline,
    layout: wgpu::BindGroupLayout,
    pub name: String,
    pub max_dim: u32,
}

/// GPU'ya yüklenmiş kaynak parçası.
pub struct Tile {
    pub width: u32,
    pub height: u32,
    texture: wgpu::Texture,
    uniform: wgpu::Buffer,
    bind: wgpu::BindGroup,
}

/// İşlenen görüntünün yazıldığı hedef; aynı boyutta yeniden kullanılır.
pub struct Target {
    pub width: u32,
    pub height: u32,
    texture: wgpu::Texture,
    readback: wgpu::Buffer,
    stride: u32,
}

pub fn gpu() -> Result<&'static Gpu, String> {
    static GPU: OnceLock<Result<Gpu, String>> = OnceLock::new();
    GPU.get_or_init(|| pollster::block_on(Gpu::new())).as_ref().map_err(|e| e.clone())
}

impl Gpu {
    async fn new() -> Result<Gpu, String> {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle_from_env());
        let adapter = instance
            .request_adapter(&wgpu::RequestAdapterOptions {
                power_preference: wgpu::PowerPreference::HighPerformance,
                ..Default::default()
            })
            .await
            .map_err(|e| format!("Ekran kartı bulunamadı: {e}"))?;
        let info = adapter.get_info();
        let limits = wgpu::Limits::downlevel_defaults().using_resolution(adapter.limits());
        let max_dim = limits.max_texture_dimension_2d;
        let (device, queue) = adapter
            .request_device(&wgpu::DeviceDescriptor { required_limits: limits, ..Default::default() })
            .await
            .map_err(|e| format!("Ekran kartı açılamadı: {e}"))?;
        let module = device.create_shader_module(wgpu::include_wgsl!("develop.wgsl"));
        let layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: None,
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Uint,
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 1,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Uniform,
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                },
            ],
        });
        let pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            bind_group_layouts: &[Some(&layout)],
            ..Default::default()
        });
        let pipeline = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
            label: Some("develop"),
            layout: Some(&pl),
            vertex: wgpu::VertexState {
                module: &module,
                entry_point: Some("vs"),
                compilation_options: Default::default(),
                buffers: &[],
            },
            primitive: Default::default(),
            depth_stencil: None,
            multisample: Default::default(),
            fragment: Some(wgpu::FragmentState {
                module: &module,
                entry_point: Some("fs"),
                compilation_options: Default::default(),
                targets: &[Some(wgpu::TextureFormat::Rgba8Unorm.into())],
            }),
            multiview_mask: None,
            cache: None,
        });
        Ok(Gpu { device, queue, pipeline, layout, name: format!("{} ({:?})", info.name, info.backend), max_dim })
    }

    fn texture(&self, width: u32, height: u32, format: wgpu::TextureFormat, usage: wgpu::TextureUsages) -> wgpu::Texture {
        self.device.create_texture(&wgpu::TextureDescriptor {
            label: None,
            size: wgpu::Extent3d { width, height, depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format,
            usage,
            view_formats: &[],
            texture_binding_view_dimension: None,
        })
    }

    fn buffer(&self, size: u64, usage: wgpu::BufferUsages) -> wgpu::Buffer {
        self.device.create_buffer(&wgpu::BufferDescriptor { label: None, size, usage, mapped_at_creation: false })
    }

    pub fn tile(&self, width: u32, height: u32) -> Tile {
        use wgpu::{BufferUsages as B, TextureUsages as T};
        let texture =
            self.texture(width, height, wgpu::TextureFormat::Rgba16Uint, T::TEXTURE_BINDING | T::COPY_DST);
        let uniform = self.buffer(std::mem::size_of::<Params>() as u64, B::UNIFORM | B::COPY_DST);
        let bind = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: None,
            layout: &self.layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: wgpu::BindingResource::TextureView(&texture.create_view(&Default::default())),
                },
                wgpu::BindGroupEntry { binding: 1, resource: uniform.as_entire_binding() },
            ],
        });
        Tile { width, height, texture, uniform, bind }
    }

    pub fn target(&self, width: u32, height: u32) -> Target {
        use wgpu::{BufferUsages as B, TextureUsages as T};
        let texture =
            self.texture(width, height, wgpu::TextureFormat::Rgba8Unorm, T::RENDER_ATTACHMENT | T::COPY_SRC);
        let stride = (width * 4).next_multiple_of(wgpu::COPY_BYTES_PER_ROW_ALIGNMENT);
        let readback = self.buffer(stride as u64 * height as u64, B::MAP_READ | B::COPY_DST);
        Target { width, height, texture, readback, stride }
    }

    /// `pixels`: RGBA, 16 bit, sıkışık satırlar.
    pub fn upload(&self, t: &Tile, pixels: &[u16]) {
        self.queue.write_texture(
            t.texture.as_image_copy(),
            bytemuck::cast_slice(pixels),
            wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(t.width * 8), rows_per_image: None },
            t.texture.size(),
        );
    }

    /// Görüntüyü işler; her satırı (RGBA8) sırayla `row` fonksiyonuna verir.
    pub fn render(
        &self,
        t: &Tile,
        s: &Target,
        params: &Params,
        mut row: impl FnMut(usize, &[u8]),
    ) -> Result<(), String> {
        self.queue.write_buffer(&t.uniform, 0, bytemuck::bytes_of(params));
        let mut enc = self.device.create_command_encoder(&Default::default());
        {
            let view = s.texture.create_view(&Default::default());
            let mut pass = enc.begin_render_pass(&wgpu::RenderPassDescriptor {
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                ..Default::default()
            });
            pass.set_pipeline(&self.pipeline);
            pass.set_bind_group(0, &t.bind, &[]);
            pass.draw(0..3, 0..1);
        }
        enc.copy_texture_to_buffer(
            s.texture.as_image_copy(),
            wgpu::TexelCopyBufferInfo {
                buffer: &s.readback,
                layout: wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(s.stride), rows_per_image: None },
            },
            s.texture.size(),
        );
        self.queue.submit([enc.finish()]);
        let (tx, rx) = std::sync::mpsc::channel();
        s.readback.map_async(wgpu::MapMode::Read, .., move |r| drop(tx.send(r)));
        self.device.poll(wgpu::PollType::wait_indefinitely()).map_err(|e| e.to_string())?;
        rx.recv().map_err(|e| e.to_string())?.map_err(|e| e.to_string())?;
        {
            let data = s.readback.get_mapped_range(..).map_err(|e| e.to_string())?;
            for y in 0..s.height as usize {
                let o = y * s.stride as usize;
                row(y, &data[o..o + s.width as usize * 4]);
            }
        }
        s.readback.unmap();
        Ok(())
    }
}
