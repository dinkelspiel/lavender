//
// This file was auto-generated using the following command:
//
// jai tools/gen_bindings.jai
//




Clay_String :: struct {
    isStaticallyAllocated: bool;
    length:                s32;

    chars:                 *u8;
}

Clay_StringSlice :: struct {
    length:    s32;
    chars:     *u8;
    baseChars: *u8;
}

Clay_Context :: struct {}

Clay_Arena :: struct {
    nextAllocation: u64;
    capacity:       u64;
    memory:         *u8;
}

Clay_Dimensions :: struct {
    width:  float;
    height: float;
}

Clay_Vector2 :: struct {
    x: float;
    y: float;
}

Clay_Color :: struct {
    r: float;
    g: float;
    b: float;
    a: float;
}

Clay_BoundingBox :: struct {
    x:      float;
    y:      float;
    width:  float;
    height: float;
}

Clay_ElementId :: struct {
    id:       u32;
    offset:   u32;
    baseId:   u32;
    stringId: Clay_String;
}

Clay_ElementIdArray :: struct {
    capacity:      s32;
    length:        s32;
    internalArray: *Clay_ElementId;
}

Clay_CornerRadius :: struct {
    topLeft:     float;
    topRight:    float;
    bottomLeft:  float;
    bottomRight: float;
}

Clay_LayoutDirection :: enum u8 {
    CLAY_LEFT_TO_RIGHT :: 0;

    CLAY_TOP_TO_BOTTOM :: 1;
}

Clay_LayoutAlignmentX :: enum u8 {
    CLAY_ALIGN_X_LEFT   :: 0;

    CLAY_ALIGN_X_RIGHT  :: 1;

    CLAY_ALIGN_X_CENTER :: 2;
}

Clay_LayoutAlignmentY :: enum u8 {
    CLAY_ALIGN_Y_TOP    :: 0;

    CLAY_ALIGN_Y_BOTTOM :: 1;

    CLAY_ALIGN_Y_CENTER :: 2;
}

Clay__SizingType :: enum u8 {
    CLAY__SIZING_TYPE_FIT     :: 0;

    CLAY__SIZING_TYPE_GROW    :: 1;

    CLAY__SIZING_TYPE_PERCENT :: 2;

    CLAY__SIZING_TYPE_FIXED   :: 3;
}

Clay_ChildAlignment :: struct {
    x: Clay_LayoutAlignmentX;
    y: Clay_LayoutAlignmentY;
}

Clay_SizingMinMax :: struct {
    min: float;
    max: float;
}

Clay_SizingAxis :: struct {
    size: union {
        minMax:  Clay_SizingMinMax;
        percent: float;
    };

    type: Clay__SizingType;
}

Clay_Sizing :: struct {
    width:  Clay_SizingAxis;
    height: Clay_SizingAxis;
}

Clay_Padding :: struct {
    left:   u16;
    right:  u16;
    top:    u16;
    bottom: u16;
}

Clay__Clay_PaddingWrapper :: struct {
    wrapped: Clay_Padding;
}

Clay_LayoutConfig :: struct {
    sizing:          Clay_Sizing;
    padding:         Clay_Padding;
    childGap:        u16;
    childAlignment:  Clay_ChildAlignment;
    layoutDirection: Clay_LayoutDirection;
}

Clay__Clay_LayoutConfigWrapper :: struct {
    wrapped: Clay_LayoutConfig;
}

CLAY_LAYOUT_DEFAULT: Clay_LayoutConfig #elsewhere libclay;

Clay_TextElementConfigWrapMode :: enum u8 {
    CLAY_TEXT_WRAP_WORDS    :: 0;

    CLAY_TEXT_WRAP_NEWLINES :: 1;

    CLAY_TEXT_WRAP_NONE     :: 2;
}

Clay_TextAlignment :: enum u8 {
    CLAY_TEXT_ALIGN_LEFT   :: 0;

    CLAY_TEXT_ALIGN_CENTER :: 1;

    CLAY_TEXT_ALIGN_RIGHT  :: 2;
}

Clay_TextElementConfig :: struct {
    userData:      *void;

    textColor:     Clay_Color;

    fontId:        u16;

    fontSize:      u16;

    letterSpacing: u16;

    lineHeight:    u16;

    wrapMode:      Clay_TextElementConfigWrapMode;

    textAlignment: Clay_TextAlignment;
}

Clay__Clay_TextElementConfigWrapper :: struct {
    wrapped: Clay_TextElementConfig;
}

Clay_AspectRatioElementConfig :: struct {
    aspectRatio: float;
}

Clay__Clay_AspectRatioElementConfigWrapper :: struct {
    wrapped: Clay_AspectRatioElementConfig;
}

Clay_ImageElementConfig :: struct {
    imageData: *void;
}

Clay__Clay_ImageElementConfigWrapper :: struct {
    wrapped: Clay_ImageElementConfig;
}

Clay_FloatingAttachPointType :: enum u8 {
    CLAY_ATTACH_POINT_LEFT_TOP      :: 0;
    CLAY_ATTACH_POINT_LEFT_CENTER   :: 1;
    CLAY_ATTACH_POINT_LEFT_BOTTOM   :: 2;
    CLAY_ATTACH_POINT_CENTER_TOP    :: 3;
    CLAY_ATTACH_POINT_CENTER_CENTER :: 4;
    CLAY_ATTACH_POINT_CENTER_BOTTOM :: 5;
    CLAY_ATTACH_POINT_RIGHT_TOP     :: 6;
    CLAY_ATTACH_POINT_RIGHT_CENTER  :: 7;
    CLAY_ATTACH_POINT_RIGHT_BOTTOM  :: 8;
}

Clay_FloatingAttachPoints :: struct {
    element: Clay_FloatingAttachPointType;
    parent:  Clay_FloatingAttachPointType;
}

Clay_PointerCaptureMode :: enum u8 {
    CLAY_POINTER_CAPTURE_MODE_CAPTURE     :: 0;

    CLAY_POINTER_CAPTURE_MODE_PASSTHROUGH :: 1;
}

Clay_FloatingAttachToElement :: enum u8 {
    CLAY_ATTACH_TO_NONE            :: 0;

    CLAY_ATTACH_TO_PARENT          :: 1;

    CLAY_ATTACH_TO_ELEMENT_WITH_ID :: 2;

    CLAY_ATTACH_TO_ROOT            :: 3;
}

Clay_FloatingClipToElement :: enum u8 {
    CLAY_CLIP_TO_NONE            :: 0;

    CLAY_CLIP_TO_ATTACHED_PARENT :: 1;
}

Clay_FloatingElementConfig :: struct {
    offset:             Clay_Vector2;

    expand:             Clay_Dimensions;

    parentId:           u32;

    zIndex:             s16;

    attachPoints:       Clay_FloatingAttachPoints;

    pointerCaptureMode: Clay_PointerCaptureMode;

    attachTo:           Clay_FloatingAttachToElement;

    clipTo:             Clay_FloatingClipToElement;
}

Clay__Clay_FloatingElementConfigWrapper :: struct {
    wrapped: Clay_FloatingElementConfig;
}

Clay_CustomElementConfig :: struct {
    customData: *void;
}

Clay__Clay_CustomElementConfigWrapper :: struct {
    wrapped: Clay_CustomElementConfig;
}

Clay_ClipElementConfig :: struct {
    horizontal:  bool;
    vertical:    bool;
    childOffset: Clay_Vector2;
}

Clay__Clay_ClipElementConfigWrapper :: struct {
    wrapped: Clay_ClipElementConfig;
}

Clay_BorderWidth :: struct {
    left:            u16;
    right:           u16;
    top:             u16;
    bottom:          u16;

    betweenChildren: u16;
}

Clay_BorderElementConfig :: struct {
    color: Clay_Color;
    width: Clay_BorderWidth;
}

Clay__Clay_BorderElementConfigWrapper :: struct {
    wrapped: Clay_BorderElementConfig;
}

Clay_TextRenderData :: struct {
    stringContents: Clay_StringSlice;

    textColor:      Clay_Color;

    fontId:         u16;
    fontSize:       u16;

    letterSpacing:  u16;

    lineHeight:     u16;
}

Clay_RectangleRenderData :: struct {
    backgroundColor: Clay_Color;

    cornerRadius:    Clay_CornerRadius;
}

Clay_ImageRenderData :: struct {
    backgroundColor: Clay_Color;

    cornerRadius:    Clay_CornerRadius;

    imageData:       *void;
}

Clay_CustomRenderData :: struct {
    backgroundColor: Clay_Color;

    cornerRadius:    Clay_CornerRadius;

    customData:      *void;
}

Clay_ScrollRenderData :: struct {
    horizontal: bool;
    vertical:   bool;
}

Clay_ClipRenderData :: Clay_ScrollRenderData;

Clay_BorderRenderData :: struct {
    color:        Clay_Color;

    cornerRadius: Clay_CornerRadius;

    width:        Clay_BorderWidth;
}

Clay_RenderData :: union {
    rectangle: Clay_RectangleRenderData;

    text:      Clay_TextRenderData;

    image:     Clay_ImageRenderData;

    custom:    Clay_CustomRenderData;

    border:    Clay_BorderRenderData;

    clip:      Clay_ClipRenderData;
}

Clay_ScrollContainerData :: struct {
    scrollPosition:            *Clay_Vector2;

    scrollContainerDimensions: Clay_Dimensions;

    contentDimensions:         Clay_Dimensions;

    config:                    Clay_ClipElementConfig;

    found:                     bool;
}

Clay_ElementData :: struct {
    boundingBox: Clay_BoundingBox;

    found:       bool;
}

Clay_RenderCommandType :: enum u8 {
    CLAY_RENDER_COMMAND_TYPE_NONE          :: 0;

    CLAY_RENDER_COMMAND_TYPE_RECTANGLE     :: 1;

    CLAY_RENDER_COMMAND_TYPE_BORDER        :: 2;

    CLAY_RENDER_COMMAND_TYPE_TEXT          :: 3;

    CLAY_RENDER_COMMAND_TYPE_IMAGE         :: 4;

    CLAY_RENDER_COMMAND_TYPE_SCISSOR_START :: 5;

    CLAY_RENDER_COMMAND_TYPE_SCISSOR_END   :: 6;

    CLAY_RENDER_COMMAND_TYPE_CUSTOM        :: 7;
}

Clay_RenderCommand :: struct {
    boundingBox: Clay_BoundingBox;

    renderData:  Clay_RenderData;

    userData:    *void;

    id:          u32;

    zIndex:      s16;

    commandType: Clay_RenderCommandType;
}

Clay_RenderCommandArray :: struct {
    capacity:      s32;

    length:        s32;

    internalArray: *Clay_RenderCommand;
}

Clay_PointerDataInteractionState :: enum u8 {
    CLAY_POINTER_DATA_PRESSED_THIS_FRAME  :: 0;

    CLAY_POINTER_DATA_PRESSED             :: 1;

    CLAY_POINTER_DATA_RELEASED_THIS_FRAME :: 2;

    CLAY_POINTER_DATA_RELEASED            :: 3;
}

Clay_PointerData :: struct {
    position: Clay_Vector2;

    state:    Clay_PointerDataInteractionState;
}

Clay_ElementDeclaration :: struct {
    id:              Clay_ElementId;

    layout:          Clay_LayoutConfig;

    backgroundColor: Clay_Color;

    cornerRadius:    Clay_CornerRadius;

    aspectRatio:     Clay_AspectRatioElementConfig;

    image:           Clay_ImageElementConfig;

    floating:        Clay_FloatingElementConfig;

    custom:          Clay_CustomElementConfig;

    clip:            Clay_ClipElementConfig;

    border:          Clay_BorderElementConfig;

    userData:        *void;
}

Clay__Clay_ElementDeclarationWrapper :: struct {
    wrapped: Clay_ElementDeclaration;
}

Clay_ErrorType :: enum u8 {
    CLAY_ERROR_TYPE_TEXT_MEASUREMENT_FUNCTION_NOT_PROVIDED :: 0;

    CLAY_ERROR_TYPE_ARENA_CAPACITY_EXCEEDED                :: 1;

    CLAY_ERROR_TYPE_ELEMENTS_CAPACITY_EXCEEDED             :: 2;

    CLAY_ERROR_TYPE_TEXT_MEASUREMENT_CAPACITY_EXCEEDED     :: 3;

    CLAY_ERROR_TYPE_DUPLICATE_ID                           :: 4;

    CLAY_ERROR_TYPE_FLOATING_CONTAINER_PARENT_NOT_FOUND    :: 5;

    CLAY_ERROR_TYPE_PERCENTAGE_OVER_1                      :: 6;

    CLAY_ERROR_TYPE_INTERNAL_ERROR                         :: 7;
}

Clay_ErrorData :: struct {
    errorType: Clay_ErrorType;

    errorText: Clay_String;

    userData:  *void;
}

Clay_ErrorHandler :: struct {
    errorHandlerFunction: #type (errorText: Clay_ErrorData) -> void #c_call;

    userData:             *void;
}

Clay_MinMemorySize :: () -> u32 #foreign libclay;

Clay_CreateArenaWithCapacityAndMemory :: (capacity: u64, memory: *void) -> Clay_Arena #foreign libclay;

Clay_SetPointerState :: (position: Clay_Vector2, pointerDown: bool) -> void #foreign libclay;

Clay_Initialize :: (arena: Clay_Arena, layoutDimensions: Clay_Dimensions, errorHandler: Clay_ErrorHandler) -> *Clay_Context #foreign libclay;

Clay_GetCurrentContext :: () -> *Clay_Context #foreign libclay;

Clay_SetCurrentContext :: (_context: *Clay_Context) -> void #foreign libclay;

Clay_UpdateScrollContainers :: (enableDragScrolling: bool, scrollDelta: Clay_Vector2, deltaTime: float) -> void #foreign libclay;

Clay_GetScrollOffset :: () -> Clay_Vector2 #foreign libclay;

Clay_SetLayoutDimensions :: (dimensions: Clay_Dimensions) -> void #foreign libclay;

Clay_BeginLayout :: () -> void #foreign libclay;

Clay_EndLayout :: () -> Clay_RenderCommandArray #foreign libclay;

Clay_GetElementId :: (idString: Clay_String) -> Clay_ElementId #foreign libclay;

Clay_GetElementIdWithIndex :: (idString: Clay_String, index: u32) -> Clay_ElementId #foreign libclay;

Clay_GetElementData :: (id: Clay_ElementId) -> Clay_ElementData #foreign libclay;

Clay_Hovered :: () -> bool #foreign libclay;

Clay_OnHover :: (onHoverFunction: #type (elementId: Clay_ElementId, pointerData: Clay_PointerData, userData: s64) -> void #c_call, userData: s64) -> void #foreign libclay;

Clay_PointerOver :: (elementId: Clay_ElementId) -> bool #foreign libclay;

Clay_GetPointerOverIds :: () -> Clay_ElementIdArray #foreign libclay;

Clay_GetScrollContainerData :: (id: Clay_ElementId) -> Clay_ScrollContainerData #foreign libclay;

Clay_SetMeasureTextFunction :: (measureTextFunction: #type (text: Clay_StringSlice, config: *Clay_TextElementConfig, userData: *void) -> Clay_Dimensions #c_call, userData: *void) -> void #foreign libclay;

Clay_SetQueryScrollOffsetFunction :: (queryScrollOffsetFunction: #type (elementId: u32, userData: *void) -> Clay_Vector2 #c_call, userData: *void) -> void #foreign libclay;

Clay_RenderCommandArray_Get :: (array: *Clay_RenderCommandArray, index: s32) -> *Clay_RenderCommand #foreign libclay;

Clay_SetDebugModeEnabled :: (enabled: bool) -> void #foreign libclay;

Clay_IsDebugModeEnabled :: () -> bool #foreign libclay;

Clay_SetCullingEnabled :: (enabled: bool) -> void #foreign libclay;

Clay_GetMaxElementCount :: () -> s32 #foreign libclay;

Clay_SetMaxElementCount :: (maxElementCount: s32) -> void #foreign libclay;

Clay_GetMaxMeasureTextCacheWordCount :: () -> s32 #foreign libclay;

Clay_SetMaxMeasureTextCacheWordCount :: (maxMeasureTextCacheWordCount: s32) -> void #foreign libclay;

Clay_ResetMeasureTextCache :: () -> void #foreign libclay;

Clay__OpenElement :: () -> void #foreign libclay;
Clay__ConfigureOpenElement :: (config: Clay_ElementDeclaration) -> void #foreign libclay;
Clay__ConfigureOpenElementPtr :: (config: *Clay_ElementDeclaration) -> void #foreign libclay;
Clay__CloseElement :: () -> void #foreign libclay;
Clay__HashString :: (key: Clay_String, offset: u32, seed: u32) -> Clay_ElementId #foreign libclay;
Clay__OpenTextElement :: (text: Clay_String, textConfig: *Clay_TextElementConfig) -> void #foreign libclay;
Clay__StoreTextElementConfig :: (config: Clay_TextElementConfig) -> *Clay_TextElementConfig #foreign libclay;
Clay__GetParentElementId :: () -> u32 #foreign libclay;

Clay__debugViewHighlightColor: Clay_Color #elsewhere libclay;
Clay__debugViewWidth: u32 #elsewhere libclay;

#scope_file

