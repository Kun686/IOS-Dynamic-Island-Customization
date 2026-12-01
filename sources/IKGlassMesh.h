// QuartzCore's compositor mesh. Positions and texture coordinates use layer units (0...1).
#import <QuartzCore/QuartzCore.h>

typedef struct {
    CGPoint from;
    struct { CGFloat x, y, z; } to;
} IKGlassVertex;

typedef struct {
    uint32_t indices[4];
    float crease[4];
} IKGlassFace;

@protocol IKGlassMesh
+ (instancetype)meshTransformWithVertexCount:(NSUInteger)vertexCount vertices:(const IKGlassVertex *)vertices
                                  faceCount:(NSUInteger)faceCount faces:(const IKGlassFace *)faces
                         depthNormalization:(NSString *)normalization;
- (NSUInteger)vertexCount;
- (NSUInteger)faceCount;
- (IKGlassVertex)vertexAtIndex:(NSUInteger)index;
- (IKGlassFace)faceAtIndex:(NSUInteger)index;
@end
