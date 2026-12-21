#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>

NS_ASSUME_NONNULL_BEGIN

/// Codificador H.264 por software (Cisco OpenH264 / CPU).
/// Permite seguir codificando y enviando vídeo a la moto cuando la pantalla del
/// iPhone está bloqueada o apagada y iOS revoca el hardware VideoToolbox.
@interface OpenH264EncoderBridge : NSObject

@property (nonatomic, readonly) BOOL isConfigured;

- (BOOL)configureWithWidth:(int)width
                    height:(int)height
                       fps:(int)fps
                bitrateBps:(int)bitrateBps;

- (void)requestKeyframe;

/// Codifica un CVPixelBuffer BGRA a una unidad de acceso H.264 Annex-B.
- (nullable NSData *)encodePixelBuffer:(CVPixelBufferRef)pixelBuffer
                            isKeyframe:(BOOL *)isKeyframe;

- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
