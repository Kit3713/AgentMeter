# Keep kotlinx.serialization generated serializers if R8 minification is enabled
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt

-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}

-keep,includedescriptorclasses class biz.collver.aipocket.**$$serializer { *; }
-keepclassmembers class biz.collver.aipocket.** {
    *** Companion;
}
-keepclasseswithmembers class biz.collver.aipocket.** {
    kotlinx.serialization.KSerializer serializer(...);
}
