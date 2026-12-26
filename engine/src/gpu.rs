//! wgpu ile işleme: her platformda aynı shader.
use crate::settings::Params;
use std::sync::OnceLock;

pub struct Gpu {
    device: wgpu::Device,
    queue: wgpu::Queue,
    develop: wgpu::RenderPipeline,
    prepare: wgpu::RenderPipeline,
    denoise: wgpu::RenderPipeline,
    smooth: wgpu::RenderPipeline,
    finish: wgpu::RenderPipeline,
    pub name: String,
    pub max_dim: u32,
}

/// GPU'ya yüklenmiş kaynak parçası ve üzerinde çalışılan ara dokular.
pub struct Tile {
    pub width: u32,
    pub height: u32,
    raw: wgpu::Texture,
    work: [wgpu::Texture; 2],
    uniform: wgpu::Buffer,
    /// `run_detail` sonucunun bulunduğu ara doku.
    ready: usize,
}

/// detail.wgsl geçişi.
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Pass {
    Denoise,
    Smooth,
    Finish,
}

#[repr(C)]
#[derive(Clone, Copy, bytemuck::Pod, bytemuck::Zeroable, PartialEq, Debug)]
pub struct Step {
    pub a: [f32; 4],
    pub b: [f32; 4],
    pub c: [f32; 4],
}

/// İşlenen görüntünün yazıldığı hedef; aynı boyutta yeniden kullanılır.
pub struct Target {
    pub width: u32,
    pub height: u32,
    texture: wgpu::Texture,
    readback: wgpu::Buffer,
    stride: u32,
}

const WORK: wgpu::TextureFormat = wgpu::TextureFormat::Rgba16Float;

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
        let develop = device.create_shader_module(wgpu::include_wgsl!("develop.wgsl"));
        let detail = device.create_shader_module(wgpu::include_wgsl!("detail.wgsl"));
        let pipeline = |module: &wgpu::ShaderModule, entry: &str, format: wgpu::TextureFormat| {
            device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: Some(entry),
                layout: None,
                vertex: wgpu::VertexState {
                    module,
                    entry_point: Some("vs"),
                    compilation_options: Default::default(),
                    buffers: &[],
                },
                primitive: Default::default(),
                depth_stencil: None,
                multisample: Default::default(),
                fragment: Some(wgpu::FragmentState {
                    module,
                    entry_point: Some(entry),
                    compilation_options: Default::default(),
                    targets: &[Some(format.into())],
                }),
                multiview_mask: None,
                cache: None,
            })
        };
        Ok(Gpu {
            develop: pipeline(&develop, "fs", wgpu::TextureFormat::Rgba8Unorm),
            prepare: pipeline(&detail, "prepare", WORK),
            denoise: pipeline(&detail, "denoise", WORK),
            smooth: pipeline(&detail, "smooth_w", WORK),
            finish: pipeline(&detail, "finish", WORK),
            name: format!("{} ({:?})", info.name, info.backend),
            max_dim,
            device,
            queue,
        })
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
        let raw = self.texture(width, height, wgpu::TextureFormat::Rgba16Uint, T::TEXTURE_BINDING | T::COPY_DST);
        let work = [0, 1].map(|_| self.texture(width, height, WORK, T::TEXTURE_BINDING | T::RENDER_ATTACHMENT));
        let uniform = self.buffer(std::mem::size_of::<Params>() as u64, B::UNIFORM | B::COPY_DST);
        Tile { width, height, raw, work, uniform, ready: 0 }
    }

    /// Yerel ışık haritası (guide.rs).
    pub fn guide(&self, width: u32, height: u32, data: &[[f32; 4]]) -> wgpu::TextureView {
        use wgpu::TextureUsages as T;
        let t = self.texture(width, height, wgpu::TextureFormat::Rgba32Float, T::TEXTURE_BINDING | T::COPY_DST);
        self.write(&t, 16, bytemuck::cast_slice(data));
        t.create_view(&Default::default())
    }

    /// Maske başına bir katman (mask.rs).
    pub fn brushes(&self, width: u32, height: u32, layers: u32) -> wgpu::Texture {
        self.device.create_texture(&wgpu::TextureDescriptor {
            label: None,
            size: wgpu::Extent3d { width, height, depth_or_array_layers: layers },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rg8Unorm,
            usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
            view_formats: &[],
            texture_binding_view_dimension: None,
        })
    }

    pub fn write_brush(&self, t: &wgpu::Texture, layer: u32, data: &[[u8; 2]]) {
        let mut to = t.as_image_copy();
        to.origin.z = layer;
        self.queue.write_texture(
            to,
            data.as_flattened(),
            wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(t.width() * 2), rows_per_image: None },
            wgpu::Extent3d { width: t.width(), height: t.height(), depth_or_array_layers: 1 },
        );
    }

    fn write(&self, t: &wgpu::Texture, pixel: u32, data: &[u8]) {
        self.queue.write_texture(
            t.as_image_copy(),
            data,
            wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(t.width() * pixel), rows_per_image: None },
            t.size(),
        );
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
        self.write(&t.raw, 8, bytemuck::cast_slice(pixels));
    }

    fn bind(&self, p: &wgpu::RenderPipeline, entries: &[(u32, wgpu::BindingResource)]) -> wgpu::BindGroup {
        let entries: Vec<_> = entries
            .iter()
            .map(|(binding, r)| wgpu::BindGroupEntry { binding: *binding, resource: r.clone() })
            .collect();
        self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: None,
            layout: &p.get_bind_group_layout(0),
            entries: &entries,
        })
    }

    fn draw(enc: &mut wgpu::CommandEncoder, p: &wgpu::RenderPipeline, bind: &wgpu::BindGroup, to: &wgpu::Texture) {
        let view = to.create_view(&Default::default());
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
        pass.set_pipeline(p);
        pass.set_bind_group(0, bind, &[]);
        pass.draw(0..3, 0..1);
    }

    /// Yüklenen parçaya komşuluk işlemlerini uygular; sonuç parçada kalır.
    pub fn run_detail(&self, t: &mut Tile, steps: &[(Pass, Step)]) {
        use wgpu::{BindingResource::TextureView, BufferUsages as B};
        let mut enc = self.device.create_command_encoder(&Default::default());
        let raw = t.raw.create_view(&Default::default());
        Self::draw(&mut enc, &self.prepare, &self.bind(&self.prepare, &[(0, TextureView(&raw))]), &t.work[0]);
        let mut from = 0;
        for (pass, step) in steps {
            let p = match pass {
                Pass::Denoise => &self.denoise,
                Pass::Smooth => &self.smooth,
                Pass::Finish => &self.finish,
            };
            let u = self.buffer(std::mem::size_of::<Step>() as u64, B::UNIFORM | B::COPY_DST);
            self.queue.write_buffer(&u, 0, bytemuck::bytes_of(step));
            let view = t.work[from].create_view(&Default::default());
            let bind = self.bind(p, &[(1, TextureView(&view)), (2, u.as_entire_binding())]);
            from = 1 - from;
            Self::draw(&mut enc, p, &bind, &t.work[from]);
        }
        self.queue.submit([enc.finish()]);
        t.ready = from;
    }

    /// Görüntüyü işler; her satırı (RGBA8) sırayla `row` fonksiyonuna verir.
    pub fn render(
        &self,
        t: &Tile,
        s: &Target,
        guide: &wgpu::TextureView,
        brushes: &wgpu::Texture,
        params: &Params,
        mut row: impl FnMut(usize, &[u8]),
    ) -> Result<(), String> {
        self.queue.write_buffer(&t.uniform, 0, bytemuck::bytes_of(params));
        let mut enc = self.device.create_command_encoder(&Default::default());
        let view = t.work[t.ready].create_view(&Default::default());
        let brushes = brushes.create_view(&wgpu::TextureViewDescriptor {
            dimension: Some(wgpu::TextureViewDimension::D2Array),
            ..Default::default()
        });
        let bind = self.bind(
            &self.develop,
            &[
                (0, wgpu::BindingResource::TextureView(&view)),
                (1, t.uniform.as_entire_binding()),
                (2, wgpu::BindingResource::TextureView(guide)),
                (3, wgpu::BindingResource::TextureView(&brushes)),
            ],
        );
        Self::draw(&mut enc, &self.develop, &bind, &s.texture);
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
