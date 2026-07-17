    private static func boxBlur(cgImage: CGImage, radius: Int) -> CGImage {
        guard cgImage.width > 0, cgImage.height > 0 else {
            return cgImage
        }

        let filter = CIFilter(name: "CIGaussianBlur")!
        filter.setValue(CIImage(cgImage: cgImage), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)

        guard let output = filter.outputImage,
              let result = sharedCIContext.createCGImage(output, from: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)) else {
            return cgImage
        }
        return result
    }