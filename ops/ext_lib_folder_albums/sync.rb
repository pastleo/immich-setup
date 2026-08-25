#!/usr/bin/env ruby

require_relative '../immich-client/lib'
require_relative '../utils'
require 'set'
require 'pathname'
require 'fileutils'

SCRIPT_DIR = File.dirname(__FILE__)
DONE_ALBUMS_FILE = File.join(SCRIPT_DIR, 'synced-albums.txt')
WARNING_FILE = File.join(SCRIPT_DIR, 'warning.log')

load_dotenv(File.join(SCRIPT_DIR, '../.env'))
EXTERNAL_LIBRARY_HOST_PATH = ENV['EXTERNAL_LIBRARY_HOST_PATH']
EXTERNAL_LIBRARY_CONTAINER_PATH = ENV['EXTERNAL_LIBRARY_CONTAINER_PATH']
EXTERNAL_LIBRARY_ALBUM_LEVEL = ENV['EXTERNAL_LIBRARY_ALBUM_LEVEL']&.to_i || 2

unless EXTERNAL_LIBRARY_HOST_PATH.is_a?(String) && EXTERNAL_LIBRARY_CONTAINER_PATH.is_a?(String)
  puts("env EXTERNAL_LIBRARY_HOST_PATH or EXTERNAL_LIBRARY_CONTAINER_PATH not set.")
  exit 1
end
base_path = Pathname.new(ENV['EXTERNAL_LIBRARY_HOST_PATH'])
unless base_path.directory?
  puts("#{path} is not a directory.")
  exit 1
end

immich_albums = immich_api('/albums')

FileUtils.touch(DONE_ALBUMS_FILE)
done_albums = Set.new(File.read(DONE_ALBUMS_FILE).split("\n"))

directories = Dir.glob(base_path.join('**/*/'))
directories_size = directories.size

puts("immich_albums.size: #{immich_albums.size}, external library directories.size: #{directories.size}")
album_already_done = 0
album_done = 0

File.write(WARNING_FILE, "ext_lib_folder_albums/sync.rb @ #{Time.now.to_s}\n=================================\n", mode: 'a+')
empty_album_count = 0
asset_not_found_count = 0

directories.each_with_index do |directory_path, index|
  album_name = directory_path[(base_path.to_s.size + 1)..-1].sub(/\/$/, '')
  if done_albums.include?(album_name)
    album_already_done += 1
    next
  end

  next if album_name.split("/").size < EXTERNAL_LIBRARY_ALBUM_LEVEL

  asset_pathes = Dir.glob(Pathname.new(directory_path).join('**/*')).filter do |file_path|
    !File.directory?(file_path)
  end

  if asset_pathes.size == 0
    File.write(WARNING_FILE, "empty folder album: #{album_name} @ #{directory_path}\n", mode: 'a+')
    empty_album_count += 1
    next
  end

  puts("[#{index + 1}/#{directories_size}]: #{album_name}")

  begin
    created_immich_album = immich_albums.find do |album|
      album['albumName'] == album_name
    end

    unless created_immich_album
      puts("creating immich album...")
      created_immich_album = immich_api('/albums',
        method: Net::HTTP::Post,
        body: {
          "albumName" => album_name
        }
      )
    end

    created_immich_album_id = created_immich_album["id"]
    puts("created_immich_album_id: #{created_immich_album_id}")
    immich_album_assets = []
    search_page = 1
    loop do
      search_result = immich_api('/search/metadata',
        method: Net::HTTP::Post,
        body: {
          'albumIds' => [created_immich_album_id],
          'page' => search_page,
          'size' => 1000,
        }
      )['assets']
      immich_album_assets.concat(search_result['items'])
      break unless search_result['nextPage']

      search_page = search_result['nextPage'].to_i
    end
    immich_album_asset_ids = immich_album_assets.map {|a| a["id"]}

    asset_ids = asset_pathes.flat_map do |file_path|
      filename = file_path[(directory_path.to_s.size)..-1]
      container_asset_path = File.join(EXTERNAL_LIBRARY_CONTAINER_PATH, album_name, filename)

      immich_asset_search_result = immich_api('/search/metadata',
        method: Net::HTTP::Post,
        body: {
          'originalPath' => container_asset_path,
          'visibility' => 'timeline',
        }
      )

      immich_asset_id = immich_asset_search_result['assets']['items'].first&.[]("id")
      if immich_asset_id.is_a?(String)
        print(".")

        [immich_asset_id]
      else
        print("?")
        File.write(WARNING_FILE, "[#{album_name}] asset not found in immich: #{file_path}\n", mode: 'a+')
        asset_not_found_count += 1

        []
      end
    end
    puts("")
    all_assets_found = asset_ids.size == asset_pathes.size

    asset_ids_to_add = asset_ids.filter {|id| !immich_album_asset_ids.include?(id)}
    asset_ids_to_remove = immich_album_asset_ids.filter do |id|
      !asset_ids.include?(id)
    end.flat_map do |id|
      immich_asset = immich_api("/assets/#{id}")
      if immich_asset["id"] == id and immich_asset["originalPath"].start_with?(EXTERNAL_LIBRARY_CONTAINER_PATH)
        print("x")
        [id]
      else
        print("_")
        []
      end
    end
    puts("")

    puts("all_assets_found: #{all_assets_found}, asset_ids_to_add.size: #{asset_ids_to_add.size}, asset_ids_to_remove.size: #{asset_ids_to_remove.size}")

    adding_assets_to_album = immich_api("/albums/#{created_immich_album_id}/assets",
      method: Net::HTTP::Put,
      body: {
        "ids" => asset_ids_to_add
      }
    )
    adding_assets_to_album_all_success = adding_assets_to_album.size == asset_ids_to_add.size && adding_assets_to_album.all? {|o| o["success"]}
    puts("adding_assets_to_album: all success: #{adding_assets_to_album_all_success}")

    removing_assets_to_album = immich_api("/albums/#{created_immich_album_id}/assets",
      method: Net::HTTP::Delete,
      body: {
        "ids" => asset_ids_to_remove
      }
    )
    removing_assets_to_album_all_success = removing_assets_to_album.size == asset_ids_to_remove.size && removing_assets_to_album.all? {|o| o["success"]}
    puts("removing_assets_to_album: all success: #{removing_assets_to_album_all_success}")

    if all_assets_found and adding_assets_to_album_all_success and removing_assets_to_album_all_success
      album_done += 1
      File.write(DONE_ALBUMS_FILE, "#{album_name}\n", mode: 'a+')
    end
    puts("")
  rescue RuntimeError => error
    STDERR.puts(error)
  end
end

puts("ok: album_already_done: #{album_already_done}, album_done: #{album_done}")

if empty_album_count > 0 || asset_not_found_count > 0
  puts("warning: empty_album_count: #{empty_album_count}, asset_not_found_count: #{asset_not_found_count}, PLEASE SEE LOG:\n\t#{WARNING_FILE}")
end
File.write(WARNING_FILE, "ext_lib_folder_albums/sync.rb finished @ #{Time.now.to_s}\n", mode: 'a+')
