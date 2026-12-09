//
//  CoverDownloadServiceProtocol.swift
//  myPlayer2
//
//  miuz - Cover Download Service Protocol
//

import Foundation

@MainActor
protocol CoverDownloadServiceProtocol: AnyObject {
    func downloadCover(artist: String, album: String, size: Int) async throws -> Data
}
