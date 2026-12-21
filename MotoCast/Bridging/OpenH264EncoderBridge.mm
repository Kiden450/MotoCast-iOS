#import "OpenH264EncoderBridge.h"
#import <wels/codec_api.h>
#import <wels/codec_def.h>
#import <wels/codec_app_def.h>
#include <vector>
#include <cstring>

@interface OpenH264EncoderBridge () {
    ISVCEncoder *_encoder;
    int _width;
    int _height;
    int _fps;
    int _bitrateBps;
    long long _frameIndex;
    BOOL _forceIDR;
    std::vector<uint8_t> _yPlane;
    std::vector<uint8_t> _uPlane;
    std::vector<uint8_t> _vPlane;
}
@end

@implementation OpenH264EncoderBridge

- (instancetype)init {
    self = [super init];
    if (self) {
        _encoder = nullptr;
        _width = 0;
        _height = 0;
        _fps = 15;
        _bitrateBps = 1800000;
        _frameIndex = 0;
        _forceIDR = YES;
    }
    return self;
}

- (void)dealloc {
    [self invalidate];
}

- (BOOL)isConfigured {
    @synchronized (self) {
        return _encoder != nullptr;
    }
}

- (BOOL)configureWithWidth:(int)width
                    height:(int)height
                       fps:(int)fps
                bitrateBps:(int)bitrateBps {
    int alignedW = MAX(64, width & ~0x0F);
    int alignedH = MAX(64, height & ~0x0F);
    int safeFPS = MAX(5, MIN(30, fps));
    int safeBitrate = MAX(400000, MIN(4000000, bitrateBps));

    @synchronized (self) {
        if (_encoder != nullptr &&
            _width == alignedW &&
            _height == alignedH &&
            _fps == safeFPS &&
            _bitrateBps == safeBitrate) {
            return YES;
        }

        [self invalidateLocked];

        ISVCEncoder *enc = nullptr;
        int ret = WelsCreateSVCEncoder(&enc);
        if (ret != 0 || enc == nullptr) {
            return NO;
        }

        SEncParamExt param;
        memset(&param, 0, sizeof(SEncParamExt));
        enc->GetDefaultParams(&param);

        param.iUsageType = CAMERA_VIDEO_REAL_TIME;
        param.iPicWidth = alignedW;
        param.iPicHeight = alignedH;
        param.fMaxFrameRate = (float)safeFPS;
        param.iTargetBitrate = safeBitrate;
        param.iMaxBitrate = (int)(safeBitrate * 1.4);
        param.iRCMode = RC_BITRATE_MODE;
        param.iComplexityMode = LOW_COMPLEXITY;
        param.iTemporalLayerNum = 1;
        param.iSpatialLayerNum = 1;
        param.uiIntraPeriod = (unsigned int)MAX(4, safeFPS);
        param.eSpsPpsIdStrategy = CONSTANT_ID;
        param.iMultipleThreadIdc = 2;
        param.bEnableDenoise = false;
        param.bEnableFrameSkip = false;
        param.bEnableBackgroundDetection = false;
        param.bEnableAdaptiveQuant = false;
        param.bEnableLongTermReference = false;
        param.bPrefixNalAddingCtrl = false;

        param.sSpatialLayers[0].iVideoWidth = alignedW;
        param.sSpatialLayers[0].iVideoHeight = alignedH;
        param.sSpatialLayers[0].fFrameRate = (float)safeFPS;
        param.sSpatialLayers[0].iSpatialBitrate = safeBitrate;
        param.sSpatialLayers[0].iMaxSpatialBitrate = (int)(safeBitrate * 1.4);
        param.sSpatialLayers[0].uiProfileIdc = PRO_BASELINE;
        param.sSpatialLayers[0].sSliceArgument.uiSliceMode = SM_SINGLE_SLICE;

        ret = enc->InitializeExt(&param);
        if (ret != cmResultSuccess) {
            WelsDestroySVCEncoder(enc);
            return NO;
        }

        int videoFormat = videoFormatI420;
        enc->SetOption(ENCODER_OPTION_DATAFORMAT, &videoFormat);

        _encoder = enc;
        _width = alignedW;
        _height = alignedH;
        _fps = safeFPS;
        _bitrateBps = safeBitrate;
        _frameIndex = 0;
        _forceIDR = YES;

        size_t ySize = (size_t)alignedW * (size_t)alignedH;
        size_t uvSize = ySize / 4;
        _yPlane.assign(ySize, 0);
        _uPlane.assign(uvSize, 128);
        _vPlane.assign(uvSize, 128);
        return YES;
    }
}

- (void)requestKeyframe {
    @synchronized (self) {
        _forceIDR = YES;
    }
}

- (nullable NSData *)encodePixelBuffer:(CVPixelBufferRef)pixelBuffer
                            isKeyframe:(BOOL *)isKeyframe {
    if (isKeyframe) {
        *isKeyframe = NO;
    }
    if (!pixelBuffer) {
        return nil;
    }

    @synchronized (self) {
        if (!_encoder) {
            return nil;
        }

        CVReturn lockStatus = CVPixelBufferLockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
        if (lockStatus != kCVReturnSuccess) {
            return nil;
        }

        const uint8_t *bgraBase = (const uint8_t *)CVPixelBufferGetBaseAddress(pixelBuffer);
        size_t bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer);
        size_t srcW = CVPixelBufferGetWidth(pixelBuffer);
        size_t srcH = CVPixelBufferGetHeight(pixelBuffer);

        if (!bgraBase || srcW < (size_t)_width || srcH < (size_t)_height) {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
            return nil;
        }

        // Conversión rápida BT.601 BGRA -> YUV420P (I420)
        int w = _width;
        int h = _height;
        uint8_t *yDst = _yPlane.data();
        uint8_t *uDst = _uPlane.data();
        uint8_t *vDst = _vPlane.data();
        int halfW = w / 2;

        for (int y = 0; y < h; y++) {
            const uint8_t *row = bgraBase + (size_t)y * bytesPerRow;
            uint8_t *yRow = yDst + (size_t)y * w;
            bool chromaRow = (y & 1) == 0;
            uint8_t *uRow = chromaRow ? (uDst + (size_t)(y >> 1) * halfW) : nullptr;
            uint8_t *vRow = chromaRow ? (vDst + (size_t)(y >> 1) * halfW) : nullptr;

            for (int x = 0; x < w; x++) {
                const uint8_t *px = row + (size_t)x * 4;
                int b = px[0];
                int g = px[1];
                int r = px[2];

                int yVal = ((66 * r + 129 * g + 25 * b + 128) >> 8) + 16;
                yRow[x] = (uint8_t)(yVal < 0 ? 0 : (yVal > 255 ? 255 : yVal));

                if (chromaRow && (x & 1) == 0) {
                    int uVal = ((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128;
                    int vVal = ((112 * r - 94 * g - 18 * b + 128) >> 8) + 128;
                    int cx = x >> 1;
                    uRow[cx] = (uint8_t)(uVal < 0 ? 0 : (uVal > 255 ? 255 : uVal));
                    vRow[cx] = (uint8_t)(vVal < 0 ? 0 : (vVal > 255 ? 255 : vVal));
                }
            }
        }

        CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);

        if (_forceIDR) {
            _encoder->ForceIntraFrame(true);
            _forceIDR = NO;
        }

        SSourcePicture pic;
        memset(&pic, 0, sizeof(SSourcePicture));
        pic.iPicWidth = w;
        pic.iPicHeight = h;
        pic.iColorFormat = videoFormatI420;
        pic.iStride[0] = w;
        pic.iStride[1] = halfW;
        pic.iStride[2] = halfW;
        pic.pData[0] = yDst;
        pic.pData[1] = uDst;
        pic.pData[2] = vDst;
        pic.uiTimeStamp = (_frameIndex * 1000LL) / MAX(1, _fps);
        _frameIndex++;

        SFrameBSInfo info;
        memset(&info, 0, sizeof(SFrameBSInfo));
        int encRet = _encoder->EncodeFrame(&pic, &info);
        if (encRet != cmResultSuccess || info.eFrameType == videoFrameTypeSkip || info.iLayerNum <= 0) {
            return nil;
        }

        if (isKeyframe) {
            *isKeyframe = (info.eFrameType == videoFrameTypeIDR || info.eFrameType == videoFrameTypeI);
        }

        NSMutableData *outData = [NSMutableData dataWithCapacity:MAX(4096, info.iFrameSizeInBytes)];
        for (int layerIdx = 0; layerIdx < info.iLayerNum; layerIdx++) {
            SLayerBSInfo *layer = &info.sLayerInfo[layerIdx];
            if (layer->pBsBuf == nullptr || layer->iNalCount <= 0) {
                continue;
            }
            int layerBytes = 0;
            for (int nalIdx = 0; nalIdx < layer->iNalCount; nalIdx++) {
                layerBytes += layer->pNalLengthInByte[nalIdx];
            }
            if (layerBytes > 0) {
                [outData appendBytes:layer->pBsBuf length:(NSUInteger)layerBytes];
            }
        }

        return outData.length > 0 ? outData : nil;
    }
}

- (void)invalidate {
    @synchronized (self) {
        [self invalidateLocked];
    }
}

- (void)invalidateLocked {
    if (_encoder != nullptr) {
        _encoder->Uninitialize();
        WelsDestroySVCEncoder(_encoder);
        _encoder = nullptr;
    }
    _width = 0;
    _height = 0;
}

@end
