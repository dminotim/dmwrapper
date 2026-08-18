#import "MetalSwapChain.hpp"
#import "MetalCommandQueues.hpp"
#import "MetalOutSurface.hpp"
#import "MetalUtilsCpp.hpp"
#import "MetalImage.hpp"
#import <QuartzCore/CAMetalLayer.h>
#import <Cocoa/Cocoa.h>

#define GLFW_EXPOSE_NATIVE_COCOA
#include <GLFW/glfw3.h>
#include <GLFW/glfw3native.h>

namespace dmrender {
 struct MetalSwapChainNativeData{
     CAMetalLayer* m_layer{};
     /// The view the layer is attached to, retained. See the constructor for why it is owned
     /// here rather than borrowed from the surface.
     NSView* m_view{};
 };
    MetalSwapChain::MetalSwapChain(std::shared_ptr<Device> device, std::shared_ptr<CommandQueue> cmdLists,
                                   std::shared_ptr<Surface> outSurf, const size_t width, const size_t height)
            : SwapChain(std::move(device), std::move(cmdLists), std::move(outSurf), width, height), m_data(std::make_unique<MetalSwapChainNativeData>()) {

        // An explicit pool, because there may not be one. A C++ main() has no autorelease pool of
        // its own, and the pools GLFW opens inside glfwInit()/glfwPollEvents() are drained before
        // those calls return. Creating an autoreleased object with no pool in place leaks it and
        // logs "autoreleased with no pool in place"; every Objective-C entry point that creates
        // one therefore opens its own.
        @autoreleasepool {
            auto* mSurface = (MetalOutSurface*)m_surface.get();
            NSView* content = (NSView*) mSurface->nativeHandle();

            // Retained, so ownership does not depend on a pool draining at the right moment.
            CAMetalLayer* layer = [[CAMetalLayer layer] retain];
            layer.device = (id<MTLDevice>) m_device->nativeHandle();
            layer.pixelFormat = ToMTLPixelFormat(m_surface->getFormat());
            layer.drawableSize = CGSizeMake(m_width, m_height);

            // Both calls, in this order. `setLayer:` followed by `setWantsLayer:YES` is what makes
            // a view *layer-hosting* — the layer is ours and AppKit only composites it. Assigning
            // the layer without the second call leaves the view in neither state: it displayed
            // correctly, but AppKit had never adopted the layer, and who releases it when the view
            // is torn down was then anybody's guess. GLFW's own Metal path does exactly these two
            // calls in exactly this order.
            [content setLayer:layer];
            [content setWantsLayer:YES];

            // The view is retained for the destructor's sake. The surface hands out a borrowed
            // NSView*, and whether the window still exists when this swapchain is destroyed
            // depends on the order the application happens to release things in — RAII in one
            // scope tears the swapchain down first, an explicit shutdown sequence often destroys
            // the window first. Owning a reference makes the destructor correct either way
            // instead of correct in one of the two.
            m_data->m_view = [content retain];
            m_data->m_layer = layer;
        }
    }

    std::shared_ptr<GImage>  MetalSwapChain::acquireNextImage() {
      // nextDrawable returns an autoreleased object, and a CAMetalLayer only ever has two or three
      // drawables. With no pool in place they are never handed back, so the fourth call blocks for
      // a second and then returns nil — for good. MetalImage retains what it needs before this
      // scope closes.
      @autoreleasepool {
        // Opens the frame here rather than leaving it to the command buffer's constructor,
        // because acquiring is the first thing a frame does and everything a frame uploads —
        // uniforms, indirect commands — happens between this call and the first command buffer.
        // Those writes land in the current frame's buffer regions, so the wait that guarantees
        // the GPU has finished with those regions has to come first. Waiting before taking a
        // drawable also means the frame is not sitting on one while it blocks.
        if (auto* queue = static_cast<MetalCommandQueues*>(m_commandQueue.get())) {
            queue->beginFrame();
        }

        id<CAMetalDrawable> drawable = [m_data->m_layer nextDrawable];

        if (!drawable) {
            // The frame was opened but nothing will be submitted into it, so the permit taken
            // above has to go back — otherwise every minimised frame leaks one and the pipeline
            // deadlocks after kFramesInFlight of them.
            if (auto* queue = static_cast<MetalCommandQueues*>(m_commandQueue.get())) {
                queue->abandonFrame();
            }
            return nullptr; // the window may be minimised
        }
        auto metalImg = std::make_shared<MetalImage>(
                drawable, m_surface->getFormat(), ImageUsage::ColorTarget, ImageType::Image2D);
        return metalImg;
      }
    }
    std::uint32_t MetalSwapChain::width() const {
        return m_width;
    }
    std::uint32_t MetalSwapChain::height() const {
        return m_height;
    }

    void MetalSwapChain::recreate(uint32_t width, uint32_t height) {
        if (m_data->m_layer) {
            m_data->m_layer.drawableSize = CGSizeMake(width, height);
            m_width = width;
            m_height = height;
        }
    }

    MetalSwapChain::~MetalSwapChain(){
        // The GPU has to be finished first. Every frame this swapchain handed out ended in
        // `presentDrawable:`, and those drawables belong to the layer being released below — so
        // tearing the layer down while a command buffer is still on its way to the display is a
        // use-after-free inside the driver, at a moment that looks like "crashes when the window
        // closes" and nowhere near the code that caused it.
        if (auto* queue = static_cast<MetalCommandQueues*>(m_commandQueue.get())) {
            queue->waitIdle();
        }

        @autoreleasepool {
            if (m_data->m_view) {
                // Detached while a reference to the view is still held, so this is valid whether or
                // not the window has already gone. Only if the layer is still ours: an application
                // that swapped in its own should keep it.
                if (m_data->m_view.layer == m_data->m_layer) {
                    [m_data->m_view setLayer:nil];
                }
                [m_data->m_view release];
                m_data->m_view = nil;
            }
            if (m_data->m_layer) {
                [m_data->m_layer release];
                m_data->m_layer = nil;
            }
        }
    }
}